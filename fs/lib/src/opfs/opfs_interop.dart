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

/// `DOMException`, as far as it is read here.
@JS('DOMException')
extension type OpfsDomException._(JSObject _) implements JSObject {
  external String get name;
  external String get message;
}

/// [body], with an error the browser throws in it as the file system's exception for
/// [operation] on [path]: between two steps another tab, or another call, may remove or
/// hold a file. Anything else is thrown as it is.
Future<T> opfsTranslating<T>(
  String path,
  String operation,
  Future<T> Function() body,
) async {
  try {
    return await body();
  } catch (error, stackTrace) {
    if (!error.isA<OpfsDomException>()) rethrow;
    final thrown = error as OpfsDomException;
    Error.throwWithStackTrace(
      opfsNamedException(thrown.name, thrown.message, path, operation),
      stackTrace,
    );
  }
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
  final reader = source.stream().getReader();
  // Pieces are gathered in JavaScript memory: as WebAssembly, copying the stream's chunks
  // into Dart memory is a call across for every byte, which a caller that only passes the
  // bytes on (to a file, a request, a `Blob`) then never pays. As JavaScript there is one
  // memory, and nothing differs.
  JSUint8Array? piece;
  var filled = 0;
  try {
    while (left > 0) {
      final OpfsReadResult result;
      try {
        result = await reader.read().toDart;
      } catch (error, stackTrace) {
        // Not always a `DOMException`: Chrome fails the stream of a removed file with
        // `TypeError: network error`.
        Error.throwWithStackTrace(
          opfsIoException(path, 'Read failed: $error'),
          stackTrace,
        );
      }
      if (result.done) break;
      var chunk = result.value!;
      var length = chunk._length;
      while (length > 0 && left > 0) {
        final wanted = piece?._length ?? (left < size ? left : size);
        // A chunk that is a whole piece is handed on as it is.
        if (piece == null && length == wanted) {
          left -= wanted;
          yield chunk.toDart;
          break;
        }
        final into = piece ??= JSUint8Array.withLength(wanted);
        final take = length < wanted - filled ? length : wanted - filled;
        into._set(take == length ? chunk : chunk._subarray(0, take), filled);
        filled += take;
        left -= take;
        length -= take;
        if (length > 0) chunk = chunk._subarray(take, take + length);
        if (filled == wanted) {
          piece = null;
          filled = 0;
          yield into.toDart;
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
  final name = path ?? handle.name;
  final file = await opfsTranslating(
    name,
    'Read failed',
    () => handle.getFile().toDart,
  );
  var bytes = Uint8List(0);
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

/// What a piece is made with, without leaving JavaScript memory.
extension on JSUint8Array {
  @JS('length')
  external int get _length;

  @JS('set')
  external void _set(JSUint8Array source, int offset);

  @JS('subarray')
  external JSUint8Array _subarray(int begin, int end);
}
