// ignore_for_file: public_member_api_docs

library;

import 'dart:collection';
import 'dart:js_interop';
import 'dart:typed_data';

import 'package:fs_shim/fs.dart' as fs;
import 'package:fs_shim/src/common/bytes_utils.dart';
import 'package:fs_shim/src/common/fs_mixin.dart';
import 'package:fs_shim/src/common/import.dart';
import 'package:fs_shim/src/common/memory_sink.dart';
import 'package:meta/meta.dart';
import 'package:path/path.dart' as p;

import 'opfs_directory.dart';
import 'opfs_file.dart';
import 'opfs_file_stat.dart';
import 'opfs_file_system_entity.dart';
import 'opfs_file_system_exception.dart';
import 'opfs_fs.dart';
import 'opfs_interop.dart';
import 'opfs_locks.dart';
import 'opfs_write_buffer.dart';
import 'opfs_writer_worker.dart';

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

  Future<List<String>?>? _workerBase;

  /// Where this file system's root is in the origin private file system, where files are
  /// written by the writer worker; null where it is outside (a folder the person picked).
  @protected
  Future<List<String>?> get workerBase => _workerBase ??= _findWorkerBase();

  Future<List<String>?> _findWorkerBase() async {
    if (_rootHandleProvider == null) return const <String>[];
    final root = await opfsNavigator.storage.getDirectory().toDart;
    final names = await root.resolve(await _rootHandle).toDart;
    return names == null
        ? null
        : [for (final name in names.toDart) name.toDart];
  }

  /// Runs [body] holding the lock of the file at [segments], where the worker writes.
  Future<T> _holding<T>(
    List<String> segments,
    Future<T> Function() body,
  ) async {
    final base = await workerBase;
    if (base == null) return body();
    return opfsLocked(opfsLockName([...base, ...segments]), body);
  }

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
      return fileStat(path, () => parent.getFileHandle(name).toDart);
    } else {
      stat.type = type;
      stat.size = 0;
    }
    return stat;
  }

  /// What `stat` says of the file [handle] gives: not found where it has just gone.
  @protected
  Future<OpfsFileStat> fileStat(
    String path,
    Future<OpfsFileHandle> Function() handle,
  ) async {
    final stat = OpfsFileStat();
    try {
      final file = await opfsTranslating(
        path,
        'Stat failed',
        () async => (await handle()).getFile().toDart,
      );
      stat.type = fs.FileSystemEntityType.file;
      stat.size = file.size;
      stat.modified = DateTime.fromMillisecondsSinceEpoch(
        file.lastModified.round(),
      );
    } on fs.FileSystemException catch (e) {
      if (e.status != fs.FileSystemException.statusNotFound) rethrow;
      stat.type = fs.FileSystemEntityType.notFound;
    }
    return stat;
  }

  Future<void> createDirectory(String path, {bool recursive = false}) =>
      opfsTranslating(
        path,
        'Creation failed',
        () => _createDirectory(path, recursive),
      );

  Future<void> _createDirectory(String path, bool recursive) async {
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

  Future<void> createFile(String path, {bool recursive = false}) =>
      opfsTranslating(
        path,
        'Creation failed',
        () => _createFile(path, recursive),
      );

  Future<void> _createFile(String path, bool recursive) async {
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
  }) => opfsTranslating(
    path,
    'Deletion failed',
    () => _delete(type, path, recursive),
  );

  Future<void> _delete(
    fs.FileSystemEntityType type,
    String path,
    bool recursive,
  ) async {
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
    Future<void> remove() => parent
        .removeEntry(name, OpfsRemoveOptions(recursive: recursive))
        .toDart;
    await (actual == fs.FileSystemEntityType.directory
        ? remove()
        : _holding(segments, remove));
  }

  Future<void> rename(
    fs.FileSystemEntityType type,
    String path,
    String newPath,
  ) => opfsTranslating(
    path,
    'Rename failed',
    () => _rename(type, path, newPath),
  );

  Future<void> _rename(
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
      } else if (await workerBase == null) {
        await newParent.removeEntry(newName).toDart;
      }
    }

    if (actual == fs.FileSystemEntityType.file) {
      final src = await parent.getFileHandle(name).toDart;
      final base = await workerBase;
      if (base != null) {
        await opfsLockedPair(
          opfsLockName([...base, ...segments]),
          opfsLockName([...base, ...newSegments]),
          () async {
            try {
              await src.move(newParent, newName).toDart;
            } catch (_) {
              // The source went meanwhile, which Safari reports only as
              // `UnknownError`.
              if (await _childType(parent, name) == null) {
                throw opfsNotFoundException(path, 'Rename failed');
              }
              rethrow;
            }
          },
        );
        return;
      }
      final dst = await newParent
          .getFileHandle(newName, OpfsGetFileOptions(create: true))
          .toDart;
      await opfsWriteFileHandle(dst, await opfsReadFileHandle(src));
      await parent.removeEntry(name).toDart;
    } else {
      final src = await parent.getDirectoryHandle(name).toDart;
      final dst = await newParent
          .getDirectoryHandle(newName, OpfsGetDirectoryOptions(create: true))
          .toDart;
      await _copyDirectoryInto(src, dst, segments, newSegments);
      await parent.removeEntry(name, OpfsRemoveOptions(recursive: true)).toDart;
    }
  }

  Future<void> _copyDirectoryInto(
    OpfsDirectoryHandle src,
    OpfsDirectoryHandle dst,
    List<String> from,
    List<String> to,
  ) async {
    final children = await opfsListValues(src).toList();
    final base = await workerBase;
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
        await _copyDirectoryInto(
          srcChild,
          dstChild,
          [...from, childName],
          [...to, childName],
        );
      } else if (base != null) {
        await OpfsWriterWorker.instance.copy(
          base,
          [...base, ...from, childName],
          [...base, ...to, childName],
          opfsPathContext.joinAll(['/', ...from, childName]),
        );
      } else {
        final srcChild = await src.getFileHandle(childName).toDart;
        final dstChild = await dst
            .getFileHandle(childName, OpfsGetFileOptions(create: true))
            .toDart;
        await opfsWriteFileHandle(dstChild, await opfsReadFileHandle(srcChild));
      }
    }
  }

  Future<void> copyFile(fs.File file, String newPath) =>
      opfsTranslating(file.path, 'Copy failed', () => _copyFile(file, newPath));

  Future<void> _copyFile(fs.File file, String newPath) async {
    final segments = opfsPathSegments(file.path);
    final newSegments = opfsPathSegments(newPath);
    final base = await workerBase;
    if (base != null) {
      // The worker checks both ends as it copies.
      await OpfsWriterWorker.instance.copy(
        base,
        [...base, ...segments],
        [...base, ...newSegments],
        file.path,
      );
      return;
    }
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
    await opfsWriteFileHandle(dst, await opfsReadFileHandle(src));
  }

  /// The handle of the existing file at [path].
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
    return opfsTranslating(
      path,
      'Read failed',
      () => parent.getFileHandle(name).toDart,
    );
  }

  @override
  Future<Object> fileBlob(String path) async {
    final handle = await existingFileHandle(path);
    return opfsTranslating(path, 'Read failed', () => handle.getFile().toDart);
  }

  /// Read all the bytes of an existing file.
  Future<Uint8List> readFileBytes(String path) async =>
      opfsReadFileHandle(await existingFileHandle(path), path);

  /// Write [bytes] to [path] following [mode] (write truncates, append adds).
  Future<void> writeFileBytes(
    String path,
    Uint8List bytes, {
    fs.FileMode mode = fs.FileMode.write,
  }) async {
    final base = await workerBase;
    if (base != null) {
      // A copy: what is handed to the worker is taken from the caller.
      await writeOwnedBytes(base, path, Uint8List.fromList(bytes), mode);
      return;
    }
    await _writeFileBytesFromPage(path, bytes, mode);
  }

  /// Writes [bytes], which the caller gives up, through the worker.
  @protected
  Future<void> writeOwnedBytes(
    List<String> base,
    String path,
    Uint8List bytes,
    fs.FileMode mode,
  ) => OpfsWriterWorker.instance.put(
    base,
    [...base, ...opfsPathSegments(path)],
    bytes,
    path,
    append: mode == fs.FileMode.append,
  );

  /// Writes a file outside the origin private file system, where the worker cannot reach.
  Future<void> _writeFileBytesFromPage(
    String path,
    Uint8List bytes,
    fs.FileMode mode,
  ) async {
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

    var content = bytes;
    if (mode == fs.FileMode.append) {
      final existing = await opfsReadFileHandle(handle);
      if (existing.isNotEmpty) {
        content = bytesListToBytes([existing, bytes]);
      }
    }
    await opfsWriteFileHandle(handle, content);
  }

  /// The longest read [openRead] gives in one piece; a longer one comes in pieces of
  /// [readPieceSize].
  static const wholeReadLimit = 16 * 1024 * 1024;

  /// The pieces of a longer read: small, so that little read memory waits to be collected.
  static const readPieceSize = 1024 * 1024;

  Stream<Uint8List> openRead(fs.File file, int? start, int? end) async* {
    final handle = await existingFileHandle(file.path);
    final blob = await opfsTranslating(
      file.path,
      'Read failed',
      () => handle.getFile().toDart,
    );
    var from = 0;
    var to = blob.size;
    if (start != null || end != null) {
      final range = fileReadRange(start, end, blob.size);
      from = range.start;
      to = range.end;
    }
    final pieceSize = to - from > wholeReadLimit
        ? readPieceSize
        : wholeReadLimit;
    yield* opfsReadPieces(blob, from, to, pieceSize, file.path);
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
      final hideTemporary =
          opfsPathSegments(dirPath).isEmpty && await workerBase != null;
      for (final child in children) {
        final childName = child.name;
        if (hideTemporary && childName == opfsTemporaryDirectoryName) continue;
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
        await opfsTranslating(
          path,
          'List failed',
          () => listInto(path, handle),
        );
      } catch (e) {
        controller.addError(e);
      } finally {
        await controller.close();
      }
    });
    return controller.stream;
  }
}

/// Write sink handing what it is given to the writer worker.
///
/// Whatever its size, a write goes into a temporary file that takes the target's place on
/// [close]: the target is not touched before. What is added is gathered until [minimumWrite]
/// waits and the worker is free, then handed over; a sink closed before that writes in one
/// message. [addStream] pauses its source while more than [highWater] waits, and [flush]
/// waits only then. Outside the origin private file system the content is kept until close.
@visibleForTesting
/// OpfsWriteStreamSink representation.
class OpfsWriteStreamSink extends MemorySink
    implements fs.PositionalFileStreamSink {
  /// Write sink for [file] in [mode].
  OpfsWriteStreamSink(this._fs, this._file, this._mode);

  static const highWater = 4 * 1024 * 1024;
  static const minimumWrite = 64 * 1024;

  final FileSystemOpfsImpl _fs;
  final fs.File _file;
  final fs.FileMode _mode;

  /// The buffers filled and not handed to the worker yet, oldest first, and the one being
  /// filled. What was added since is kept as [MemorySink] keeps it.
  final _filled = Queue<OpfsWriteBuffer>();
  OpfsWriteBuffer? _filling;
  var _buffered = 0;

  List<String>? _base;
  String? _writer;
  Future<void> _writes = Future<void>.value();
  var _busy = false;
  var _inFlight = 0;
  var _keptInMemory = false;
  var _committed = false;
  (Object, StackTrace)? _failure;
  Future<void>? _closed;

  /// Bytes added and not handed to the worker.
  int get _waiting => _buffered + contentLength;

  @override
  void add(List<int> data) {
    // Once a write has failed nothing more is written, so nothing more is kept: close
    // reports the failure.
    if (_failure != null || data.isEmpty) return;
    // A buffer is taken once enough waits to be handed over, and only where the worker
    // writes: a file open for a few bytes keeps just those.
    if (_filling == null &&
        (_base == null || _waiting + data.length < minimumWrite)) {
      super.add(data);
    } else {
      if (contentLength > 0) _buffer(takeContent());
      _buffer(asUint8List(data));
    }
    _pump();
  }

  /// Copies [bytes] into buffers, after what is in them.
  void _buffer(Uint8List bytes) {
    var at = 0;
    while (at < bytes.length) {
      final buffer = _filling ??= OpfsWriteBuffer.take();
      final count = buffer.fill(bytes, at);
      at += count;
      _buffered += count;
      if (buffer.isFull) {
        _filled.add(buffer);
        _filling = null;
      }
    }
  }

  void _pump() {
    if (_keptInMemory ||
        _busy ||
        _failure != null ||
        _closed != null ||
        _waiting < minimumWrite) {
      return;
    }
    _busy = true;
    _writes = _drain()
        .then<void>(
          (_) {},
          onError: (Object e, StackTrace s) {
            _failure = (e, s);
            _discard();
          },
        )
        .whenComplete(() {
          _busy = false;
          _pump();
        });
  }

  Future<void> _drain() async {
    final base = _base ??= await _fs.workerBase;
    if (base == null) {
      _keptInMemory = true;
      return;
    }
    final writer = _writer ??= await OpfsWriterWorker.instance.open(
      base,
      _file.path,
    );
    await _handOver(writer);
  }

  /// Hands [writer] all that waits, oldest first.
  Future<void> _handOver(String writer) async {
    final worker = OpfsWriterWorker.instance;
    while (_waiting > 0) {
      final OpfsWriteBuffer? buffer;
      if (_filled.isNotEmpty) {
        buffer = _filled.removeFirst();
      } else {
        buffer = _filling;
        _filling = null;
      }
      if (buffer == null) {
        final bytes = takeContent();
        _inFlight = bytes.length;
        await worker.write(writer, bytes, _file.path);
      } else {
        _buffered -= buffer.length;
        _inFlight = buffer.length;
        OpfsWriteBuffer.give(
          await worker.writeBuffer(
            writer,
            buffer.data,
            buffer.length,
            _file.path,
          ),
        );
      }
      _inFlight = 0;
    }
  }

  /// Lets go of all that waits: nothing more of it is written.
  void _discard() {
    takeContent();
    for (final buffer in [..._filled, ?_filling]) {
      OpfsWriteBuffer.give(buffer.data);
    }
    _filled.clear();
    _filling = null;
    _buffered = 0;
  }

  Future<void> _drained() async {
    while (_busy) {
      await _writes;
    }
  }

  bool get _full => !_keptInMemory && _waiting + _inFlight > highWater;

  @override
  Future<void> flush() async {
    while (_busy && _full) {
      await _writes;
    }
  }

  /// Writes [data] at [position] of the temporary file, in the worker, after all that was added before it:
  /// the worker's handle writes at any position. It is as busy as the pump, and takes its turn.
  @override
  Future<void> writeAt(int position, List<int> data) async {
    RangeError.checkNotNegative(position, 'position');
    if (_closed != null) throw StateError('The sink is closed');
    // Nothing is written, and the sink is not failed, where there is no worker to write in.
    final base = _base ??= await _fs.workerBase;
    if (base == null) {
      throw UnsupportedError(
        'Writing at a position needs the writer worker, and this folder is written by the page',
      );
    }
    // After the pump, which may have started while the worker was looked for.
    while (_busy) {
      await _writes;
    }
    if (_closed != null) throw StateError('The sink is closed');
    if (_failure case (final error, final stackTrace)) {
      Error.throwWithStackTrace(error, stackTrace);
    }
    // Handed over to the worker, which takes the buffer: it must be this one's own.
    final bytes = Uint8List.fromList(data);
    _busy = true;
    final write = _writeAt(base, position, bytes);
    _writes = write
        .then<void>(
          (_) {},
          onError: (Object e, StackTrace s) {
            _failure = (e, s);
            _discard();
          },
        )
        .whenComplete(() {
          _busy = false;
          _pump();
        });
    await write;
  }

  Future<void> _writeAt(
    List<String> base,
    int position,
    Uint8List bytes,
  ) async {
    final writer = _writer ??= await OpfsWriterWorker.instance.open(
      base,
      _file.path,
    );
    // What was added first is in the file first, so `add` goes after the furthest byte written.
    await _handOver(writer);
    await OpfsWriterWorker.instance.writeAt(
      writer,
      bytes,
      position,
      _file.path,
    );
  }

  @override
  Future<void> addStream(Stream<List<int>> stream) async {
    // The source is held back while what is gathered waits for the worker.
    await for (final data in stream) {
      add(data);
      if (_full) await flush();
    }
  }

  @override
  Future close() => _closed ??= super.close().whenComplete(() async {
    await _drained();
    // Anything left was given up.
    _discard();
    final writer = _writer;
    if (writer != null && !_committed) {
      try {
        await OpfsWriterWorker.instance.abort(writer, _file.path);
      } on fs.FileSystemException {
        // The close has already failed with why. A temporary file the abort could not
        // remove is removed by a later write once abandoned.
      }
    }
  });

  @override
  Future<void> onClose() async {
    await _drained();
    if (_failure case (final error, final stackTrace)) {
      Error.throwWithStackTrace(error, stackTrace);
    }
    final base = _base ??= await _fs.workerBase;
    if (base == null) {
      await _fs.writeFileBytes(_file.path, takeContent(), mode: _mode);
      return;
    }
    final writer = _writer;
    if (writer == null) {
      await _fs.writeOwnedBytes(base, _file.path, takeContent(), _mode);
      return;
    }
    await _handOver(writer);
    _committed = true;
    await OpfsWriterWorker.instance.commit(
      writer,
      base,
      [...base, ...opfsPathSegments(_file.path)],
      _file.path,
      append: _mode == fs.FileMode.append,
    );
  }
}
