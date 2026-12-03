// ignore_for_file: public_member_api_docs

/// Minimal raw web interop to the Origin Private File System (OPFS) API.
///
/// Only the subset of
/// https://developer.mozilla.org/en-US/docs/Web/API/File_System_API/Origin_private_file_system
/// needed by the file system implementation is bound here. Everything is kept
/// private to the package.
library;

import 'dart:js_interop';
import 'dart:js_interop_unsafe';
import 'dart:typed_data';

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
}

/// `FileSystemFileHandle`.
extension type OpfsFileHandle._(JSObject _) implements OpfsHandle {
  external JSPromise<OpfsFileBlob> getFile();

  external JSPromise<OpfsWritableFileStream> createWritable([
    OpfsCreateWritableOptions options,
  ]);

  /// Moves the file to [name] in [parent], over a file of that name, in one
  /// step. Not in every browser: see [opfsCanMove].
  external JSPromise<JSAny?> move(OpfsDirectoryHandle parent, String name);
}

/// `FileSystemWritableFileStream`.
extension type OpfsWritableFileStream._(JSObject _) implements JSObject {
  external JSPromise<JSAny?> write(JSAny data);

  external JSPromise<JSAny?> seek(int position);

  external JSPromise<JSAny?> truncate(int size);

  external JSPromise<JSAny?> close();

  /// Gives up what was written: the file stays as it was.
  external JSPromise<JSAny?> abort();
}

/// `File` (a `Blob`) as returned by [OpfsFileHandle.getFile].
extension type OpfsFileBlob._(JSObject _) implements JSObject {
  external int get size;

  external double get lastModified;

  external JSPromise<JSArrayBuffer> arrayBuffer();

  /// The bytes from [start] to [end], read only when asked for.
  external OpfsFileBlob slice(int start, int end);

  external OpfsReadableStream stream();
}

/// `ReadableStream` of a [OpfsFileBlob].
extension type OpfsReadableStream._(JSObject _) implements JSObject {
  external OpfsStreamReader getReader();
}

extension type OpfsStreamReader._(JSObject _) implements JSObject {
  external JSPromise<OpfsStreamReadResult> read();

  external JSPromise<JSAny?> cancel();
}

extension type OpfsStreamReadResult._(JSObject _) implements JSObject {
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

/// Read all the bytes of a file handle.
Future<Uint8List> opfsReadFileHandle(OpfsFileHandle handle) async {
  final file = await handle.getFile().toDart;
  final buffer = await file.arrayBuffer().toDart;
  return buffer.toDart.asUint8List();
}

/// Whether [handle] can be moved ([OpfsFileHandle.move]).
bool opfsCanMove(OpfsFileHandle handle) => handle.has('move');

/// Opens a writer on [handle]. What it writes replaces the file when the writer
/// is closed, never before. With [append] it starts from the file's content (which
/// the browser copies) and writes at its end.
Future<OpfsWritableFileStream> opfsOpenWritable(
  OpfsFileHandle handle, {
  bool append = false,
}) async {
  final writable = await handle
      .createWritable(OpfsCreateWritableOptions(keepExistingData: append))
      .toDart;
  if (append) {
    try {
      final size = (await handle.getFile().toDart).size;
      await writable.seek(size).toDart;
    } catch (_) {
      await opfsAbortWritable(writable);
      rethrow;
    }
  }
  return writable;
}

/// Aborts [writable]. A writer that failed or is closed has nothing left to give
/// up, so a failure to abort is ignored.
Future<void> opfsAbortWritable(OpfsWritableFileStream writable) async {
  try {
    await writable.abort().toDart;
  } catch (_) {}
}

Future<void> _writeAll(
  OpfsFileHandle handle,
  JSAny? data, {
  bool append = false,
}) async {
  final writable = await opfsOpenWritable(handle, append: append);
  try {
    if (data != null) {
      await writable.write(data).toDart;
    }
  } catch (_) {
    await opfsAbortWritable(writable);
    rethrow;
  }
  await writable.close().toDart;
}

/// Write [bytes] to a file handle: in place of its content, or after it with
/// [append]. A write that fails leaves the file as it was.
Future<void> opfsWriteFileHandle(
  OpfsFileHandle handle,
  Uint8List bytes, {
  bool append = false,
}) => _writeAll(handle, bytes.isEmpty ? null : bytes.toJS, append: append);

/// Replaces the content of [target] by that of [source]. The browser copies it:
/// the bytes are never held in memory here.
Future<void> opfsCopyFileHandle(
  OpfsFileHandle source,
  OpfsFileHandle target,
) async => _writeAll(target, await source.getFile().toDart);
