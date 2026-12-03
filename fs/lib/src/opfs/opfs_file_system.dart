// ignore_for_file: public_member_api_docs

library;

import 'dart:js_interop';
import 'dart:typed_data';

import 'package:fs_shim/fs.dart' as fs;
import 'package:fs_shim/src/common/bytes_utils.dart';
import 'package:fs_shim/src/common/fs_mixin.dart';
import 'package:fs_shim/src/common/import.dart';
import 'package:meta/meta.dart';
import 'package:path/path.dart' as p;

import 'opfs_directory.dart';
import 'opfs_file.dart';
import 'opfs_file_stat.dart';
import 'opfs_file_system_entity.dart';
import 'opfs_file_system_exception.dart';
import 'opfs_fs.dart';
import 'opfs_interop.dart';

/// OPFS file system implementation.
class FileSystemOpfsImpl extends Object
    with FileSystemMixin
    implements FileSystemOpfsWeb {
  /// By default the root is the OPFS root (`navigator.storage.getDirectory()`,
  /// unique per origin, a shared instance is used).
  ///
  /// A custom [rootHandleProvider] can be given to root the file system at any
  /// `FileSystemDirectoryHandle` (e.g. picked by the user through
  /// `window.showDirectoryPicker()`).
  FileSystemOpfsImpl({this._rootHandleProvider});

  final Future<OpfsDirectoryHandle> Function()? _rootHandleProvider;

  OpfsDirectoryHandle? _root;

  Future<OpfsDirectoryHandle> get _rootHandle async => _root ??=
      await (_rootHandleProvider?.call() ??
          opfsNavigator.storage.getDirectory().toDart);

  @override
  String get name => 'opfs';

  @override
  bool get supportsLink => false;

  @override
  bool get supportsFileLink => false;

  @override
  bool get supportsRandomAccess => false;

  @override
  p.Context get path => opfsPathContext;

  @override
  p.Context get pathContext => path;

  @override
  fs.Directory directory(String path) => OpfsDirectory(this, path);

  @override
  fs.File file(String path) => OpfsFile(this, path);

  @override
  fs.Link link(String path) =>
      throw UnsupportedError('Links are not supported on OPFS');

  @override
  fs.Directory get currentDirectory => directory(path.current);

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      (other is FileSystemOpfsImpl &&
          runtimeType == other.runtimeType &&
          _rootHandleProvider == null &&
          other._rootHandleProvider == null);

  @override
  int get hashCode => name.hashCode;

  @override
  String toString() => name;

  // ---------------------------------------------------------------------------
  // Internal navigation helpers
  // ---------------------------------------------------------------------------

  /// Navigate to the directory identified by [dirSegments] (name segments,
  /// without the leading separator).
  ///
  /// Returns `null` if any segment is missing or is not a directory.
  Future<OpfsDirectoryHandle?> _navigate(
    List<String> dirSegments, {
    bool create = false,
  }) async {
    var handle = await _rootHandle;
    for (final segment in dirSegments) {
      try {
        handle = await handle
            .getDirectoryHandle(
              segment,
              OpfsGetDirectoryOptions(create: create),
            )
            .toDart;
      } catch (_) {
        return null;
      }
    }
    return handle;
  }

  /// Like [_navigate] but throws, as io, a not a directory exception when one
  /// of the [dirSegments] is a file, a not found exception otherwise.
  Future<OpfsDirectoryHandle> _navigateOrThrow(
    List<String> dirSegments,
    String path,
    String message, {
    bool create = false,
  }) async {
    var handle = await _rootHandle;
    for (final segment in dirSegments) {
      try {
        handle = await handle
            .getDirectoryHandle(
              segment,
              OpfsGetDirectoryOptions(create: create),
            )
            .toDart;
      } catch (_) {
        if (await _childType(handle, segment) == fs.FileSystemEntityType.file) {
          throw opfsNotADirectoryException(path, message);
        }
        throw opfsNotFoundException(path, message);
      }
    }
    return handle;
  }

  /// Type of the child named [name] in [parent], or `null` if not found.
  Future<fs.FileSystemEntityType?> _childType(
    OpfsDirectoryHandle parent,
    String name,
  ) async {
    try {
      await parent.getFileHandle(name).toDart;
      return fs.FileSystemEntityType.file;
    } catch (_) {}
    try {
      await parent.getDirectoryHandle(name).toDart;
      return fs.FileSystemEntityType.directory;
    } catch (_) {}
    return null;
  }

  /// Whether the directory [handle] has no children.
  Future<bool> _isEmpty(OpfsDirectoryHandle handle) async {
    await for (final _ in opfsListValues(handle)) {
      return false;
    }
    return true;
  }

  // ---------------------------------------------------------------------------
  // Operations
  // ---------------------------------------------------------------------------

  @override
  Future<fs.FileSystemEntityType> type(
    String path, {
    bool followLinks = true,
  }) async {
    final segments = opfsPathSegments(path);
    if (segments.isEmpty) {
      return fs.FileSystemEntityType.directory;
    }
    final parent = await _navigate(segments.sublist(0, segments.length - 1));
    if (parent == null) {
      return fs.FileSystemEntityType.notFound;
    }
    return (await _childType(parent, segments.last)) ??
        fs.FileSystemEntityType.notFound;
  }

  Future<bool> exists(String path) async =>
      (await type(path)) != fs.FileSystemEntityType.notFound;

  Future<OpfsFileStat> stat(String path) async {
    final stat = OpfsFileStat();
    final segments = opfsPathSegments(path);
    if (segments.isEmpty) {
      stat.type = fs.FileSystemEntityType.directory;
      return stat;
    }
    final parent = await _navigate(segments.sublist(0, segments.length - 1));
    if (parent == null) {
      stat.type = fs.FileSystemEntityType.notFound;
      return stat;
    }
    final name = segments.last;
    final type = await _childType(parent, name);
    if (type == null) {
      stat.type = fs.FileSystemEntityType.notFound;
    } else if (type == fs.FileSystemEntityType.file) {
      final handle = await parent.getFileHandle(name).toDart;
      final file = await handle.getFile().toDart;
      stat.type = type;
      stat.size = file.size;
      stat.modified = DateTime.fromMillisecondsSinceEpoch(
        file.lastModified.round(),
      );
    } else {
      stat.type = type;
      stat.size = 0;
    }
    return stat;
  }

  Future<void> createDirectory(String path, {bool recursive = false}) async {
    final segments = opfsPathSegments(path);
    if (segments.isEmpty) {
      // Root always exists.
      return;
    }
    final parentSegments = segments.sublist(0, segments.length - 1);
    final parent = await _navigateOrThrow(
      parentSegments,
      path,
      'Creation failed',
      create: recursive,
    );
    final name = segments.last;
    final existing = await _childType(parent, name);
    if (existing == fs.FileSystemEntityType.directory) {
      return;
    }
    if (existing == fs.FileSystemEntityType.file) {
      throw opfsAlreadyExistsException(path, 'Creation failed');
    }
    await parent
        .getDirectoryHandle(name, OpfsGetDirectoryOptions(create: true))
        .toDart;
  }

  Future<void> createFile(String path, {bool recursive = false}) async {
    final segments = opfsPathSegments(path);
    if (segments.isEmpty) {
      throw opfsIsADirectoryException(path, 'Creation failed');
    }
    final parentSegments = segments.sublist(0, segments.length - 1);
    final parent = await _navigateOrThrow(
      parentSegments,
      path,
      'Creation failed',
      create: recursive,
    );
    final name = segments.last;
    final existing = await _childType(parent, name);
    if (existing == fs.FileSystemEntityType.directory) {
      throw opfsIsADirectoryException(path, 'Creation failed');
    }
    if (existing == fs.FileSystemEntityType.file) {
      // Leave untouched.
      return;
    }
    await parent.getFileHandle(name, OpfsGetFileOptions(create: true)).toDart;
  }

  Future<void> delete(
    fs.FileSystemEntityType type,
    String path, {
    bool recursive = false,
  }) async {
    final segments = opfsPathSegments(path);
    if (segments.isEmpty) {
      throw opfsNotFoundException(path, 'Deletion failed');
    }
    final parentSegments = segments.sublist(0, segments.length - 1);
    final parent = await _navigate(parentSegments);
    if (parent == null) {
      throw opfsNotFoundException(path, 'Deletion failed');
    }
    final name = segments.last;
    final actual = await _childType(parent, name);
    if (actual == null) {
      throw opfsNotFoundException(path, 'Deletion failed');
    }
    if (actual != type) {
      if (actual == fs.FileSystemEntityType.directory) {
        throw opfsIsADirectoryException(path, 'Deletion failed');
      }
      throw opfsNotADirectoryException(path, 'Deletion failed');
    }
    if (actual == fs.FileSystemEntityType.directory && !recursive) {
      final dir = await parent.getDirectoryHandle(name).toDart;
      if (!await _isEmpty(dir)) {
        throw opfsNotEmptyException(path, 'Deletion failed');
      }
    }
    try {
      await parent
          .removeEntry(name, OpfsRemoveOptions(recursive: recursive))
          .toDart;
    } catch (e) {
      if (actual == fs.FileSystemEntityType.directory) {
        throw opfsNotEmptyException(path, 'Deletion failed');
      }
      rethrow;
    }
  }

  Future<void> rename(
    fs.FileSystemEntityType type,
    String path,
    String newPath,
  ) async {
    final segments = opfsPathSegments(path);
    final newSegments = opfsPathSegments(newPath);
    if (segments.isEmpty || newSegments.isEmpty) {
      throw opfsNotFoundException(path, 'Rename failed');
    }
    final parent = await _navigateOrThrow(
      segments.sublist(0, segments.length - 1),
      path,
      'Rename failed',
    );
    final name = segments.last;
    final actual = await _childType(parent, name);
    if (actual == null) {
      throw opfsNotFoundException(path, 'Rename failed');
    }
    // Same path, nothing to do (as io).
    if (pathSegmentsEqual(newSegments, segments)) {
      return;
    }
    // A directory cannot be moved below itself (as io).
    if (actual == fs.FileSystemEntityType.directory &&
        pathSegmentsStartWith(newSegments, segments)) {
      throw opfsInvalidArgumentException(path, 'Rename failed');
    }

    final newParent = await _navigateOrThrow(
      newSegments.sublist(0, newSegments.length - 1),
      path,
      'Rename failed',
    );
    final newName = newSegments.last;
    final newActual = await _childType(newParent, newName);

    if (newActual != null) {
      if (newActual != actual) {
        if (actual == fs.FileSystemEntityType.directory) {
          throw opfsNotADirectoryException(path, 'Rename failed');
        }
        throw opfsIsADirectoryException(path, 'Rename failed');
      }
      if (newActual == fs.FileSystemEntityType.directory) {
        final dir = await newParent.getDirectoryHandle(newName).toDart;
        if (!await _isEmpty(dir)) {
          throw opfsNotEmptyException(path, 'Rename failed');
        }
        await newParent.removeEntry(newName).toDart;
      }
      // A file in the way stays until the one renamed takes its place.
    }

    if (actual == fs.FileSystemEntityType.file) {
      final src = await parent.getFileHandle(name).toDart;
      if (opfsCanMove(src)) {
        await src.move(newParent, newName).toDart;
      } else {
        final dst = await newParent
            .getFileHandle(newName, OpfsGetFileOptions(create: true))
            .toDart;
        await opfsCopyFileHandle(src, dst);
        await parent.removeEntry(name).toDart;
      }
    } else {
      final src = await parent.getDirectoryHandle(name).toDart;
      final dst = await newParent
          .getDirectoryHandle(newName, OpfsGetDirectoryOptions(create: true))
          .toDart;
      await _copyDirectoryInto(src, dst);
      await parent.removeEntry(name, OpfsRemoveOptions(recursive: true)).toDart;
    }
  }

  Future<void> _copyDirectoryInto(
    OpfsDirectoryHandle src,
    OpfsDirectoryHandle dst,
  ) async {
    final children = await opfsListValues(src).toList();
    for (final child in children) {
      final childName = child.name;
      if (child.kind == 'directory') {
        final srcChild = await src.getDirectoryHandle(childName).toDart;
        final dstChild = await dst
            .getDirectoryHandle(
              childName,
              OpfsGetDirectoryOptions(create: true),
            )
            .toDart;
        await _copyDirectoryInto(srcChild, dstChild);
      } else {
        final srcChild = await src.getFileHandle(childName).toDart;
        final dstChild = await dst
            .getFileHandle(childName, OpfsGetFileOptions(create: true))
            .toDart;
        await opfsCopyFileHandle(srcChild, dstChild);
      }
    }
  }

  Future<void> copyFile(fs.File file, String newPath) async {
    final segments = opfsPathSegments(file.path);
    final newSegments = opfsPathSegments(newPath);
    if (segments.isEmpty) {
      throw opfsNotFoundException(file.path, 'Copy failed');
    }
    final parent = await _navigateOrThrow(
      segments.sublist(0, segments.length - 1),
      file.path,
      'Copy failed',
    );
    final name = segments.last;
    final actual = await _childType(parent, name);
    if (actual == null) {
      throw opfsNotFoundException(file.path, 'Copy failed');
    }
    if (actual == fs.FileSystemEntityType.directory) {
      throw opfsIsADirectoryException(file.path, 'Copy failed');
    }

    final newParent = await _navigateOrThrow(
      newSegments.sublist(0, newSegments.length - 1),
      file.path,
      'Copy failed',
    );
    final newName = newSegments.last;
    final newActual = await _childType(newParent, newName);
    if (newActual == fs.FileSystemEntityType.directory) {
      throw opfsIsADirectoryException(file.path, 'Copy failed');
    }

    final src = await parent.getFileHandle(name).toDart;
    final dst = await newParent
        .getFileHandle(newName, OpfsGetFileOptions(create: true))
        .toDart;
    await opfsCopyFileHandle(src, dst);
  }

  /// The handle of the existing file at [path], or the exception io would throw.
  @protected
  Future<OpfsFileHandle> existingFileHandle(String path) async {
    final segments = opfsPathSegments(path);
    if (segments.isEmpty) {
      throw opfsIsADirectoryException(path, 'Read failed');
    }
    final parent = await _navigateOrThrow(
      segments.sublist(0, segments.length - 1),
      path,
      'Read failed',
    );
    final name = segments.last;
    final actual = await _childType(parent, name);
    if (actual == fs.FileSystemEntityType.directory) {
      throw opfsIsADirectoryException(path, 'Read failed');
    }
    if (actual == null) {
      throw opfsNotFoundException(path, 'Read failed');
    }
    return parent.getFileHandle(name).toDart;
  }

  /// The file at [path] to write to, created when there is none.
  @protected
  Future<OpfsWriteTarget> fileHandleForWrite(String path) async {
    final segments = opfsPathSegments(path);
    if (segments.isEmpty) {
      throw opfsIsADirectoryException(path, 'Write failed');
    }
    final parent = await _navigateOrThrow(
      segments.sublist(0, segments.length - 1),
      path,
      'Write failed',
    );
    final name = segments.last;
    final actual = await _childType(parent, name);
    if (actual == fs.FileSystemEntityType.directory) {
      throw opfsIsADirectoryException(path, 'Write failed');
    }
    final handle = await parent
        .getFileHandle(name, OpfsGetFileOptions(create: true))
        .toDart;
    return OpfsWriteTarget(
      handle,
      removeIfEmpty: actual == null
          ? () async {
              if ((await handle.getFile().toDart).size == 0) {
                await parent.removeEntry(name).toDart;
              }
            }
          : null,
    );
  }

  /// Read all the bytes of an existing file.
  Future<Uint8List> readFileBytes(String path) async =>
      opfsReadFileHandle(await existingFileHandle(path));

  /// Write [bytes] to [path] following [mode] (write truncates, append adds).
  Future<void> writeFileBytes(
    String path,
    Uint8List bytes, {
    fs.FileMode mode = fs.FileMode.write,
  }) async {
    final target = await fileHandleForWrite(path);
    await opfsWriteFileHandle(
      target.handle,
      bytes,
      append: mode == fs.FileMode.append,
    );
  }

  /// The content of [file] from [start] to [end], read as it is listened to.
  Stream<Uint8List> openRead(fs.File file, int? start, int? end) async* {
    final handle = await existingFileHandle(file.path);
    var blob = await handle.getFile().toDart;
    if (start != null || end != null) {
      final range = fileReadRange(start, end, blob.size);
      blob = blob.slice(range.start, range.end);
    }
    final reader = blob.stream().getReader();
    try {
      while (true) {
        final result = await reader.read().toDart;
        if (result.done) {
          break;
        }
        final chunk = result.value!.toDart;
        if (chunk.isNotEmpty) {
          yield chunk;
        }
      }
    } finally {
      // Let the browser go of the file; a failure to is of no interest.
      await reader.cancel().toDart.then<void>((_) {}, onError: (_) {});
    }
  }

  FileStreamSink openWrite(
    fs.File file, {
    fs.FileMode mode = fs.FileMode.write,
  }) {
    if (mode == fs.FileMode.read) {
      throw ArgumentError("Invalid file mode '$mode' for this operation");
    }
    return OpfsWriteStreamSink(this, file, mode);
  }

  Stream<OpfsFileSystemEntity> list(
    String path, {
    bool recursive = false,
    bool followLinks = true,
  }) {
    final controller = StreamController<OpfsFileSystemEntity>();

    Future<void> listInto(String dirPath, OpfsDirectoryHandle handle) async {
      final children = await opfsListValues(handle).toList();
      for (final child in children) {
        final childName = child.name;
        final childPath = opfsPathContext.join(dirPath, childName);
        if (child.kind == 'directory') {
          controller.add(OpfsDirectory(this, childPath));
          if (recursive) {
            final subHandle = await handle.getDirectoryHandle(childName).toDart;
            await listInto(childPath, subHandle);
          }
        } else {
          controller.add(OpfsFile(this, childPath));
        }
      }
    }

    Future<void>(() async {
      try {
        final segments = opfsPathSegments(path);
        final handle = await _navigateOrThrow(segments, path, 'List failed');
        await listInto(path, handle);
      } catch (e) {
        controller.addError(e);
      } finally {
        await controller.close();
      }
    });
    return controller.stream;
  }
}

/// A file to write to, as [FileSystemOpfsImpl.fileHandleForWrite] gives it.
class OpfsWriteTarget {
  /// The target [handle]; [removeIfEmpty] when the file was created for it.
  OpfsWriteTarget(this.handle, {this.removeIfEmpty});

  /// The file's handle.
  final OpfsFileHandle handle;

  /// Removes the file if nothing has been written to it, for a write given up
  /// on a file that did not exist before. Null for one that did.
  final Future<void> Function()? removeIfEmpty;
}

/// Write sink streaming into the file through a `FileSystemWritableFileStream`:
/// each chunk is written as it comes, to the browser's own swap file, and the
/// content replaces the file on [close], never before. After [addError], or a
/// write that fails, the file is left as it was (and removed if the sink created
/// it).
///
/// [add] cannot wait: [addStream] holds its source back while more than
/// [maxPendingBytes] is waiting to be written, and [flush] waits for all of it.
@visibleForTesting
class OpfsWriteStreamSink implements FileStreamSink {
  /// Write sink for [file] in [mode].
  OpfsWriteStreamSink(this._fs, this._file, this._mode) {
    // An error is reported by close() too, never as unhandled.
    _done.future.ignore();
    _written = _open()..ignore();
  }

  /// How much may wait to be written before [addStream] pauses its source.
  static const maxPendingBytes = 1024 * 1024;

  final FileSystemOpfsImpl _fs;
  final fs.File _file;
  final fs.FileMode _mode;

  OpfsWriteTarget? _target;
  OpfsWritableFileStream? _writable;

  /// Completes once everything added so far is written, or with why it was not.
  late Future<void> _written;
  var _pendingBytes = 0;
  (Object, StackTrace)? _addedError;
  Future<void>? _closing;
  final _done = Completer<void>();

  Future<void> _open() async {
    final target = _target = await _fs.fileHandleForWrite(_file.path);
    _writable = await opfsOpenWritable(
      target.handle,
      append: _mode == fs.FileMode.append,
    );
  }

  /// Adds a copy of [data] (as io, the caller may reuse its buffer). Ignored
  /// once the sink is closing.
  @override
  void add(List<int> data) {
    if (_closing != null || data.isEmpty) {
      return;
    }
    final bytes = Uint8List.fromList(data);
    _pendingBytes += bytes.length;
    _written = _written.then((_) async {
      await _writable!.write(bytes.toJS).toDart;
      _pendingBytes -= bytes.length;
    })..ignore();
  }

  @override
  Future<void> addStream(Stream<List<int>> stream) {
    final added = Completer<void>();
    late final StreamSubscription<List<int>> subscription;
    subscription = stream.listen(
      (data) {
        add(data);
        if (_pendingBytes > maxPendingBytes) {
          subscription.pause();
          _written.then<void>(
            (_) => subscription.resume(),
            onError: (Object error, StackTrace stackTrace) {
              // Nothing more can be written: stop reading the source.
              subscription.cancel();
              added.completeError(error, stackTrace);
            },
          );
        }
      },
      onError: added.completeError,
      onDone: () => added.complete(_written),
      cancelOnError: true,
    );
    return added.future;
  }

  @override
  void addError(Object error, [StackTrace? stackTrace]) {
    _addedError ??= (error, stackTrace ?? StackTrace.current);
  }

  @override
  Future<void> flush() => _written;

  @override
  Future<void> close() => _closing ??= _close();

  Future<void> _close() async {
    try {
      await _written;
      if (_addedError case (final error, final stackTrace)) {
        Error.throwWithStackTrace(error, stackTrace);
      }
      await _writable!.close().toDart;
      _done.complete();
    } catch (error, stackTrace) {
      await _giveUp();
      _done.completeError(error, stackTrace);
      rethrow;
    }
  }

  Future<void> _giveUp() async {
    final writable = _writable;
    if (writable != null) {
      await opfsAbortWritable(writable);
    }
    try {
      await _target?.removeIfEmpty?.call();
    } catch (_) {
      // The error that gave the write up is the one to report.
    }
  }

  @override
  Future<void> get done => _done.future;
}
