// ignore_for_file: public_member_api_docs

/// Minimal raw web interop to the Origin Private File System (OPFS) API.
///
/// Only the subset of
/// https://developer.mozilla.org/en-US/docs/Web/API/File_System_API/Origin_private_file_system
/// needed by the file system implementation is bound here. Everything is kept
/// private to the package.
library;

import 'dart:async';
import 'dart:js_interop';
import 'dart:js_interop_unsafe';
import 'dart:typed_data';

import 'opfs_file_system_exception.dart';

@JS('navigator')
external OpfsNavigator get _navigator;

/// `navigator` accessor.
OpfsNavigator get opfsNavigator => _navigator;

extension type OpfsNavigator._(JSObject _) implements JSObject {
  external OpfsStorageManager get storage;
}

extension type OpfsStorageManager._(JSObject _) implements JSObject {
  /// `navigator.storage.getDirectory()`, returns the OPFS root directory.
  external JSPromise<OpfsDirectoryHandle> getDirectory();
}

/// Base `FileSystemHandle`.
extension type OpfsHandle._(JSObject _) implements JSObject {
  /// `'file'` or `'directory'`.
  external String get kind;

  /// Entry name.
  external String get name;

  /// Current permission state (`'granted'`, `'denied'` or `'prompt'`).
  external JSPromise<JSString> queryPermission([
    OpfsHandlePermissionDescriptor descriptor,
  ]);

  /// Request permission, returns the new permission state (`'granted'`,
  /// `'denied'` or `'prompt'`). Chromium-only, requires a user gesture when
  /// actually prompting.
  external JSPromise<JSString> requestPermission([
    OpfsHandlePermissionDescriptor descriptor,
  ]);
}

extension type OpfsHandlePermissionDescriptor._(JSObject _)
    implements JSObject {
  /// [mode] is `'read'` or `'readwrite'`.
  external factory OpfsHandlePermissionDescriptor({String mode});
}

extension type OpfsGetFileOptions._(JSObject _) implements JSObject {
  external factory OpfsGetFileOptions({bool create});
}

extension type OpfsGetDirectoryOptions._(JSObject _) implements JSObject {
  external factory OpfsGetDirectoryOptions({bool create});
}

extension type OpfsRemoveOptions._(JSObject _) implements JSObject {
  external factory OpfsRemoveOptions({bool recursive});
}

extension type OpfsCreateWritableOptions._(JSObject _) implements JSObject {
  external factory OpfsCreateWritableOptions({bool keepExistingData});
}

/// `FileSystemDirectoryHandle`.
extension type OpfsDirectoryHandle._(JSObject _) implements OpfsHandle {
  external JSPromise<OpfsFileHandle> getFileHandle(
    String name, [
    OpfsGetFileOptions options,
  ]);

  external JSPromise<OpfsDirectoryHandle> getDirectoryHandle(
    String name, [
    OpfsGetDirectoryOptions options,
  ]);

  external JSPromise<JSAny?> removeEntry(
    String name, [
    OpfsRemoveOptions options,
  ]);

  /// Async iterator over the directory values (handles).
  external OpfsAsyncIterator values();

  /// The names from this directory down to [possibleDescendant], or null where it is not in it.
  external JSPromise<JSArray<JSString>?> resolve(OpfsHandle possibleDescendant);
}

/// `FileSystemFileHandle`.
extension type OpfsFileHandle._(JSObject _) implements OpfsHandle {
  external JSPromise<OpfsFileBlob> getFile();

  external JSPromise<OpfsWritableFileStream> createWritable([
    OpfsCreateWritableOptions options,
  ]);

  /// Moves the file to [name] in [directory], over a file there.
  external JSPromise<JSAny?> move(OpfsDirectoryHandle directory, String name);
}

/// `FileSystemWritableFileStream`.
extension type OpfsWritableFileStream._(JSObject _) implements JSObject {
  external JSPromise<JSAny?> write(JSAny data);

  external JSPromise<JSAny?> seek(int position);

  external JSPromise<JSAny?> truncate(int size);

  external JSPromise<JSAny?> close();
}

/// `File` (a `Blob`) as returned by [OpfsFileHandle.getFile].
extension type OpfsFileBlob._(JSObject _) implements JSObject {
  external int get size;

  external double get lastModified;

  external JSPromise<JSArrayBuffer> arrayBuffer();

  external OpfsFileBlob slice(int start, int end);

  external OpfsReadableStream stream();
}

extension type OpfsReadableStream._(JSObject _) implements JSObject {
  external OpfsStreamReader getReader();
}

extension type OpfsStreamReader._(JSObject _) implements JSObject {
  external JSPromise<OpfsReadResult> read();

  external JSPromise<JSAny?> cancel();
}

extension type OpfsReadResult._(JSObject _) implements JSObject {
  external bool get done;
  external JSUint8Array? get value;
}

/// Async iterator helper as returned by [OpfsDirectoryHandle.values].
extension type OpfsAsyncIterator._(JSObject _) implements JSObject {
  external JSPromise<OpfsAsyncIteratorResult> next();
}

extension type OpfsAsyncIteratorResult._(JSObject _) implements JSObject {
  external bool get done;
  external OpfsHandle? get value;
}

/// Iterate the directory handle values.
Stream<OpfsHandle> opfsListValues(OpfsDirectoryHandle dir) async* {
  final iterator = dir.values();
  while (true) {
    final result = await iterator.next().toDart;
    if (result.done) {
      break;
    }
    final value = result.value;
    if (value != null) {
      yield value;
    }
  }
}

/// The bytes [from]..[to] of [file] in pieces of [size], read through its stream: unlike
/// slices read one after another, a stream keeps giving the content it was opened on when the
/// file is replaced. A stream that ends short fails, naming [path].
Stream<Uint8List> opfsReadPieces(
  OpfsFileBlob file,
  int from,
  int to,
  int size,
  String path,
) async* {
  var left = to - from;
  if (left <= 0) return;
  final source = from == 0 && to == file.size ? file : file.slice(from, to);
  if (const bool.fromEnvironment('EXP_BYOB_READ')) {
    yield* _piecesInto(source, left, size, path);
    return;
  }
  final reader = source.stream().getReader();
  Uint8List? piece;
  var filled = 0;
  if (const bool.fromEnvironment('EXP_PASS') && size < to - from) {
    // Experiment: the stream's own chunks, as they come.
    try {
      while (left > 0) {
        final result = await reader.read().toDart;
        if (result.done) break;
        final chunk = result.value!.toDart;
        final take = chunk.length < left ? chunk.length : left;
        left -= take;
        yield take == chunk.length
            ? chunk
            : Uint8List.sublistView(chunk, 0, take);
      }
      if (left != 0)
        throw opfsIoException(
          path,
          'Read failed: the file changed while it was being read',
        );
    } finally {
      unawaited(reader.cancel().toDart.then<void>((_) {}, onError: (_) {}));
    }
    return;
  }
  try {
    while (left > 0) {
      final result = await reader.read().toDart;
      if (result.done) break;
      var chunk = result.value!.toDart;
      while (chunk.isNotEmpty && left > 0) {
        final wanted = piece?.length ?? (left < size ? left : size);
        // A chunk that is a whole piece is handed on as it is.
        if (piece == null && chunk.length == wanted) {
          left -= wanted;
          yield chunk;
          break;
        }
        final into = piece ??= Uint8List(wanted);
        final take = chunk.length < wanted - filled
            ? chunk.length
            : wanted - filled;
        into.setRange(filled, filled + take, chunk);
        filled += take;
        left -= take;
        chunk = Uint8List.sublistView(chunk, take);
        if (filled == wanted) {
          piece = null;
          filled = 0;
          yield into;
        }
      }
    }
    if (left != 0) {
      throw opfsIoException(
        path,
        'Read failed: the file changed while it was being read',
      );
    }
  } finally {
    unawaited(reader.cancel().toDart.then<void>((_) {}, onError: (_) {}));
  }
}

/// Read all the bytes of a file handle, the file at [path] (its name where not given).
Future<Uint8List> opfsReadFileHandle(
  OpfsFileHandle handle, [
  String? path,
]) async {
  final file = await handle.getFile().toDart;
  var bytes = Uint8List(0);
  final name = path ?? handle.name;
  await for (final piece in opfsReadPieces(
    file,
    0,
    file.size,
    file.size,
    name,
  )) {
    bytes = piece;
  }
  return bytes;
}

/// Write all the bytes to a file handle, truncating any existing content.
Future<void> opfsWriteFileHandle(OpfsFileHandle handle, Uint8List bytes) async {
  final writable = await handle.createWritable().toDart;
  try {
    if (bytes.isNotEmpty) {
      await writable.write(bytes.toJS).toDart;
    }
  } finally {
    await writable.close().toDart;
  }
}

@JS('ArrayBuffer')
extension type _Buffer._(JSObject _) implements JSObject {
  external factory _Buffer(int length);
}

@JS('Uint8Array')
extension type _View._(JSObject _) implements JSObject {
  external factory _View(JSObject buffer, [int offset, int length]);
  external JSObject get buffer;
  external int get byteLength;
}

extension type _ByobStream._(JSObject _) implements JSObject {
  external _ByobReader getReader(JSObject options);
}

extension type _ByobReader._(JSObject _) implements JSObject {
  external JSPromise<_ByobResult> read(_View view);
  external JSPromise<JSAny?> cancel();
}

extension type _ByobResult._(JSObject _) implements JSObject {
  external bool get done;
  external _View? get value;
}

/// Experiment: each piece is filled in place by the browser (a BYOB reader), with no
/// chunk of the stream's own in between.
Stream<Uint8List> _piecesInto(
  OpfsFileBlob source,
  int length,
  int size,
  String path,
) async* {
  final options = JSObject()..setProperty('mode'.toJS, 'byob'.toJS);
  final reader = (source.stream() as _ByobStream).getReader(options);
  var left = length;
  try {
    while (left > 0) {
      final wanted = left < size ? left : size;
      JSObject buffer = _Buffer(wanted);
      var filled = 0;
      while (filled < wanted) {
        final result = await reader
            .read(_View(buffer, filled, wanted - filled))
            .toDart;
        if (result.done) {
          throw opfsIoException(
            path,
            'Read failed: the file changed while it was being read',
          );
        }
        buffer = result.value!.buffer;
        filled += result.value!.byteLength;
      }
      left -= wanted;
      yield (_View(buffer) as JSUint8Array).toDart;
    }
  } finally {
    unawaited(reader.cancel().toDart.then<void>((_) {}, onError: (_) {}));
  }
}
