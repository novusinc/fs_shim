// ignore_for_file: public_member_api_docs

/// Writes files of the origin private file system in a dedicated worker, through
/// synchronous access handles, which write into the file itself. `createWritable` is
/// not used there: in Safari it leaves a copy of every file written on disk.
///
/// A write goes into a temporary file that takes the target's place under a Web Lock on
/// the target's path, so a file only ever changes to whole content.
library;

import 'dart:async';
import 'dart:js_interop';
import 'dart:js_interop_unsafe';
import 'dart:typed_data';

import 'package:meta/meta.dart';

import 'opfs_file_system_exception.dart';

/// The folder of a file system's root that holds files being written.
const opfsTemporaryDirectoryName = '.fs_shim_tmp';

/// The Web Lock of the file at [segments] from the root of the origin private file system.
String opfsLockName(List<String> segments) => 'fs_shim:${segments.join('/')}';

/// The Web Lock of the temporary file [name] of the file system rooted at [base], held while a
/// streamed write fills it.
String opfsTemporaryLockName(List<String> base, String name) =>
    'fs_shim_temporary:${[...base, name].join('/')}';

const _source = r'''
const TEMPORARY = '.fs_shim_tmp';
const writers = new Map();
// How old a temporary file nobody holds must be to be taken as abandoned, in ms.
let abandonedAfter = 24 * 60 * 60 * 1000;
const swept = new Set();
const queues = new Map();
let counter = 0;
// How many synchronous access handles may be open at once: Safari allows about 250 in a
// page's process, which the page's own code shares.
let handleLimit = 64;
let openHandles = 0;
let mostOpen = 0;
const waiting = []; // for a handle to close, or to rest
const resting = new Set(); // streamed files whose handle is open between two pieces

// What the worker found at a path. Not `code`: every DOMException has a numeric one.
const failure = (found) => Object.assign(new Error(found), { found });

async function typeIn(directory, name) {
  try { await directory.getFileHandle(name); return 'file'; }
  catch (error) { return error.name === 'TypeMismatchError' ? 'directory' : null; }
}

async function directoryAt(segments) {
  let directory = await navigator.storage.getDirectory();
  for (const segment of segments) {
    try { directory = await directory.getDirectoryHandle(segment); }
    catch (_) { throw failure((await typeIn(directory, segment)) === 'file' ? 'notDirectory' : 'notFound'); }
  }
  return directory;
}

// The folder and name a write is for: the folder must be there, the name must not be a folder's.
async function targetOf(path) {
  if (path.length === 0) throw failure('isDirectory');
  const directory = await directoryAt(path.slice(0, -1));
  const name = path[path.length - 1];
  const type = await typeIn(directory, name);
  if (type === 'directory') throw failure('isDirectory');
  return { directory, name, exists: type === 'file' };
}

// One holder of a file at a time, across the page, its workers and tabs. Safari 15.2 and 15.3
// have no Web Locks: there, one at a time within this worker.
function locked(path, body) {
  const key = 'fs_shim:' + path.join('/');
  if (navigator.locks) return navigator.locks.request(key, body);
  const next = (queues.get(key) ?? Promise.resolve()).catch(() => {}).then(body);
  queues.set(key, next);
  return next;
}

const temporaryLock = (base, name) => 'fs_shim_temporary:' + [...base, name].join('/');

// Removes what a page that closed in the middle of a write left. A streamed write holds its
// file's lock for as long as it lasts: a handle alone does not keep a file from removal in
// Safari. A whole write ends within one request, on a file too new to be taken. (Firefox dates
// a file never opened from its first reading, so one left that early, empty, goes at a later
// sweep.)
async function sweep(folder, base) {
  for await (const [name, handle] of folder.entries()) {
    const remove = async () => {
      if (Date.now() - (await handle.getFile()).lastModified > abandonedAfter) await folder.removeEntry(name);
    };
    try {
      if (!navigator.locks) await remove();
      else await navigator.locks.request(temporaryLock(base, name), { ifAvailable: true }, (lock) => lock && remove());
    } catch (_) {}
  }
}

// Holds the lock [key] until what is returned is called, which resolves once the browser
// has let it go.
function keep(key) {
  if (!navigator.locks) return Promise.resolve(() => Promise.resolve());
  return new Promise((held) => {
    const released = navigator.locks.request(key, () => new Promise((release) => held(() => {
      release();
      return released;
    })));
  });
}

// A handle closed, or one that can be put aside: whoever waits for a handle looks again.
const lookAgain = () => waiting.shift()?.();

async function closeHandle(temporary) {
  const access = temporary.access;
  temporary.access = null;
  try {
    await access.close();
  } finally {
    openHandles--;
    lookAgain();
  }
}

// Opens the handle of [temporary] once fewer than the limit are open, putting aside the
// handle of a resting file where there is one.
async function openHandle(temporary) {
  while (openHandles >= handleLimit) {
    const [idle] = resting;
    if (idle) await putAside(idle);
    else await new Promise((resolve) => waiting.push(resolve));
  }
  mostOpen = Math.max(mostOpen, ++openHandles);
  try {
    temporary.access = await temporary.handle.createSyncAccessHandle();
  } catch (error) {
    openHandles--;
    lookAgain();
    // Safari reports a file held open elsewhere as InvalidStateError, where the standard (and
    // Chrome and Firefox) say NoModificationAllowedError.
    if (error.name === 'InvalidStateError') throw new DOMException(error.message, 'NoModificationAllowedError');
    throw error;
  }
}

function putAside(temporary) {
  resting.delete(temporary);
  temporary.leaving = (async () => {
    try { await closeHandle(temporary); } catch (error) { temporary.broken = error; }
    temporary.leaving = null;
  })();
  return temporary.leaving;
}

// The streamed file with its handle open, for a piece of it to be written.
async function wake(temporary) {
  if (temporary.leaving) await temporary.leaving;
  resting.delete(temporary);
  if (temporary.broken) throw temporary.broken;
  if (temporary.access) return;
  await openHandle(temporary);
}

function rest(temporary) {
  resting.add(temporary);
  lookAgain();
}

async function openTemporary(base) {
  const folder = await (await directoryAt(base)).getDirectoryHandle(TEMPORARY, { create: true });
  if (!swept.has(base.join('/'))) {
    swept.add(base.join('/'));
    sweep(folder, base).catch(() => {});
  }
  const name = `${Date.now().toString(36)}_${++counter}_${Math.floor(Math.random() * 1e9).toString(36)}`;
  const handle = await folder.getFileHandle(name, { create: true });
  const temporary = { folder, name, handle, lock: temporaryLock(base, name), access: null, at: 0 };
  await openHandle(temporary);
  return temporary;
}

// Writes [bytes] at [at] of the file; the file is as long as the furthest byte written, and `temporary.at`
// is where an append goes: after it.
function writeAllAt(temporary, bytes, at) {
  let done = 0;
  while (done < bytes.length) {
    const wrote = temporary.access.write(done ? bytes.subarray(done) : bytes, { at: at + done });
    if (!(wrote > 0)) throw new DOMException('Nothing more could be written', 'QuotaExceededError');
    done += wrote;
  }
  temporary.at = Math.max(temporary.at, at + bytes.length);
}

function writeAll(temporary, bytes) {
  writeAllAt(temporary, bytes, temporary.at);
}

// Adds the whole of [file], read through its stream so it is one content however it changes.
async function pour(file, temporary) {
  const reader = file.stream().getReader();
  let total = 0;
  for (;;) {
    const { done, value } = await reader.read();
    if (done) break;
    writeAll(temporary, value);
    total += value.length;
  }
  if (total !== file.size) throw new DOMException('The file changed while it was being read', 'NotReadableError');
}

// Closes the file's handle, where it is open: nothing more is written to it.
async function finish(temporary) {
  if (temporary.leaving) await temporary.leaving;
  resting.delete(temporary);
  if (temporary.broken) throw temporary.broken;
  if (temporary.access) await closeHandle(temporary);
}

// Lets go of the lock of a streamed file, once it is in its place or gone. Waited for, so
// that the lock is free when the page is told.
async function done(temporary) {
  const letGo = temporary.letGo;
  temporary.letGo = null;
  await letGo?.();
}

async function discard(temporary) {
  try { await finish(temporary); } catch (_) {}
  try { await temporary.folder.removeEntry(temporary.name); } catch (_) {}
  await done(temporary);
}

// Puts the closed temporary file in the target's place, or adds it to the target's end.
function commit(base, temporary, path, append) {
  return locked(path, async () => {
    const { directory, name, exists } = await targetOf(path);
    if (!append || !exists) {
      await temporary.handle.move(directory, name);
      return;
    }
    const joined = await openTemporary(base);
    try {
      await pour(await (await directory.getFileHandle(name)).getFile(), joined);
      await pour(await temporary.handle.getFile(), joined);
      await finish(joined);
      await joined.handle.move(directory, name);
    } catch (error) {
      await discard(joined);
      throw error;
    }
    await discard(temporary);
  });
}

// A whole write in one message. The commit checks the target; a write that cannot take it is
// discarded.
async function whole(base, path, append, fill) {
  const temporary = await openTemporary(base);
  try {
    await fill(temporary);
    await finish(temporary);
    await commit(base, temporary, path, append);
  } catch (error) {
    await discard(temporary);
    throw error;
  }
}

function writerOf(id) {
  const temporary = writers.get(id);
  if (!temporary) throw new DOMException('The writer was lost with its worker', 'InvalidStateError');
  return temporary;
}

// Adds a piece to a streamed file.
async function writePiece(id, bytes) {
  const temporary = writerOf(id);
  await wake(temporary);
  try { writeAll(temporary, bytes); }
  finally { rest(temporary); }
}

// Puts a piece at a position of a streamed file.
async function writePieceAt(id, bytes, at) {
  const temporary = writerOf(id);
  await wake(temporary);
  try { writeAllAt(temporary, bytes, at); }
  finally { rest(temporary); }
}

const operations = {
  put: (m) => whole(m.base, m.path, m.append, (t) => writeAll(t, new Uint8Array(m.data))),
  async copy(m) {
    if (m.from.length === 0) throw failure('notFound');
    const directory = await directoryAt(m.from.slice(0, -1));
    let source;
    try { source = await directory.getFileHandle(m.from[m.from.length - 1]); }
    catch (error) { throw failure(error.name === 'TypeMismatchError' ? 'isDirectory' : 'notFound'); }
    const file = await source.getFile();
    await whole(m.base, m.path, false, (t) => pour(file, t));
  },
  async open(m) {
    const temporary = await openTemporary(m.base);
    temporary.letGo = await keep(temporary.lock);
    writers.set(temporary.name, temporary);
    rest(temporary);
    return temporary.name;
  },
  write: (m) => writePiece(m.writer, new Uint8Array(m.data)),
  writeAt: (m) => writePieceAt(m.writer, new Uint8Array(m.data), m.at),
  // The first `length` bytes of a buffer, which goes back to the page.
  async writeBuffer(m) {
    await writePiece(m.writer, new Uint8Array(m.data, 0, m.length));
    return m.data;
  },
  async commit(m) {
    const temporary = writerOf(m.writer);
    writers.delete(m.writer);
    try {
      await finish(temporary);
      await commit(m.base, temporary, m.path, m.append);
      await done(temporary);
    } catch (error) {
      await discard(temporary);
      throw error;
    }
  },
  // For tests: the most handles open at once since the last time it was asked.
  mostOpen() {
    const most = mostOpen;
    mostOpen = openHandles;
    return most;
  },
  async abort(m) {
    const temporary = writers.get(m.writer);
    writers.delete(m.writer);
    if (temporary) await discard(temporary);
  },
};

onmessage = async ({ data }) => {
  if (data.abandonedAfter !== undefined) abandonedAfter = data.abandonedAfter;
  if (data.handleLimit !== undefined) handleLimit = data.handleLimit;
  try {
    const value = await operations[data.op](data);
    postMessage({ id: data.id, value }, value instanceof ArrayBuffer ? [value] : []);
  } catch (error) {
    const { found = null, name, message } = error;
    postMessage({ id: data.id, error: { found, name, message } });
  }
};
''';

@JS('Worker')
extension type _Worker._(JSObject _) implements JSObject {
  external factory _Worker(String url);
  external void postMessage(JSObject message, JSArray<JSObject> transfer);
  external set onmessage(JSFunction handler);
  external set onerror(JSFunction handler);
  external void terminate();
}

@JS('Blob')
extension type _Blob._(JSObject _) implements JSObject {
  external factory _Blob(JSArray<JSString> parts, _BlobOptions options);
}

extension type _BlobOptions._(JSObject _) implements JSObject {
  external factory _BlobOptions({String type});
}

@JS('URL.createObjectURL')
external String _createObjectUrl(JSObject blob);

extension type _Reply._(JSObject _) implements JSObject {
  external int get id;
  external JSAny? get value;
  external _Failure? get error;
}

extension type _Failure._(JSObject _) implements JSObject {
  external String? get found;
  external String get name;
  external String get message;
}

extension type _MessageEvent._(JSObject _) implements JSObject {
  external _Reply get data;
}

/// The failure of a request to the writer worker, as the exception of a file system:
/// [operation] on [path], with the browser's error [name] and [message], or what the
/// worker itself [found] at the path.
OpfsFileSystemException opfsWriterException(
  String? found,
  String name,
  String message,
  String path,
  String operation,
) => switch (found) {
  'notFound' => opfsNotFoundException(path, operation),
  'notDirectory' => opfsNotADirectoryException(path, operation),
  'isDirectory' => opfsIsADirectoryException(path, operation),
  _ => opfsNamedException(name, message, path, operation),
};

/// The one writer worker of a page, started at the first write.
class OpfsWriterWorker {
  OpfsWriterWorker._();

  static final instance = OpfsWriterWorker._();

  /// How old a temporary file nobody holds must be to be removed as abandoned.
  @visibleForTesting
  static Duration abandonedAfter = const Duration(days: 1);

  /// How many synchronous access handles the worker may have open at once.
  @visibleForTesting
  static int handleLimit = 64;

  /// The most handles the worker had open at once since this was last asked.
  @visibleForTesting
  Future<int> mostOpenHandles() async =>
      ((await _call('mostOpen', '/', 'Write failed', {})) as JSNumber)
          .toDartInt;

  _Worker? _worker;
  var _nextId = 0;
  final _pending = <int, Completer<JSAny?>>{};

  _Worker _start() {
    final url = _createObjectUrl(
      _Blob([_source.toJS].toJS, _BlobOptions(type: 'text/javascript')),
    );
    final worker = _Worker(url);
    worker.onmessage = ((_MessageEvent event) {
      final reply = event.data;
      final waiting = _pending.remove(reply.id);
      final error = reply.error;
      if (error == null) {
        waiting?.complete(reply.value);
      } else {
        waiting?.completeError(
          _WorkerFailure(error.found, error.name, error.message),
        );
      }
    }).toJS;
    worker.onerror = ((JSObject _) => _lose()).toJS;
    return worker;
  }

  /// Gives up the worker: what waits for it fails, and the next request starts another.
  void _lose() {
    final waiting = _pending.values.toList();
    _pending.clear();
    _worker?.terminate();
    _worker = null;
    for (final completer in waiting) {
      completer.completeError(
        _WorkerFailure(null, 'WorkerError', 'The writer worker failed'),
      );
    }
  }

  /// Stops the worker as if it had failed.
  @visibleForTesting
  void stopForTest() => _lose();

  /// The buffer of [data], to hand over: a view into a larger buffer is copied out first,
  /// since the whole buffer goes.
  static JSArrayBuffer _bufferOf(Uint8List data) {
    final whole =
        data.offsetInBytes == 0 &&
        data.lengthInBytes == data.buffer.lengthInBytes;
    return ((whole ? data : Uint8List.fromList(data)).toJS as JSObject)
        .getProperty<JSArrayBuffer>('buffer'.toJS);
  }

  /// Sends [operation] and waits for its answer. [data] is handed over, not copied.
  /// [message] names the call in errors, [path] its file.
  Future<JSAny?> _call(
    String operation,
    String path,
    String message,
    Map<String, JSAny?> fields, [
    JSArrayBuffer? data,
  ]) async {
    final id = _nextId++;
    final request = JSObject()
      ..setProperty('id'.toJS, id.toJS)
      ..setProperty('op'.toJS, operation.toJS)
      ..setProperty('abandonedAfter'.toJS, abandonedAfter.inMilliseconds.toJS)
      ..setProperty('handleLimit'.toJS, handleLimit.toJS);
    fields.forEach((name, value) => request.setProperty(name.toJS, value));
    final transfer = <JSObject>[];
    if (data != null) {
      request.setProperty('data'.toJS, data);
      transfer.add(data);
    }
    final done = _pending[id] = Completer<JSAny?>();
    try {
      (_worker ??= _start()).postMessage(request, transfer.toJS);
    } catch (e) {
      // Where no dedicated worker can start: a service worker, or a content security
      // policy that refuses a `blob:` worker.
      _pending.remove(id);
      throw opfsIoException(
        path,
        '$message: no writer worker can start here ($e)',
      );
    }
    try {
      return await done.future;
    } on _WorkerFailure catch (failure) {
      throw opfsWriterException(
        failure.found,
        failure.name,
        failure.message,
        path,
        message,
      );
    }
  }

  static JSArray<JSString> _segments(List<String> segments) =>
      [for (final s in segments) s.toJS].toJS;

  /// Writes [data] over the file at [target], or after its content with [append].
  Future<void> put(
    List<String> base,
    List<String> target,
    Uint8List data,
    String path, {
    required bool append,
  }) async {
    await _call('put', path, 'Write failed', {
      'base': _segments(base),
      'path': _segments(target),
      'append': append.toJS,
    }, _bufferOf(data));
  }

  /// Replaces the file at [target] by a copy of the one at [from].
  Future<void> copy(
    List<String> base,
    List<String> from,
    List<String> target,
    String path,
  ) => _call('copy', path, 'Copy failed', {
    'base': _segments(base),
    'from': _segments(from),
    'path': _segments(target),
  });

  /// Starts a temporary file for a write that comes in pieces; returns its writer.
  Future<String> open(List<String> base, String path) async =>
      ((await _call('open', path, 'Write failed', {'base': _segments(base)}))
              as JSString)
          .toDart;

  /// Adds [data], handed over, to [writer]'s file.
  Future<void> write(String writer, Uint8List data, String path) => _call(
    'write',
    path,
    'Write failed',
    {'writer': writer.toJS},
    _bufferOf(data),
  );

  /// Puts [data], handed over, at [at] of [writer]'s file.
  Future<void> writeAt(String writer, Uint8List data, int at, String path) =>
      _call('writeAt', path, 'Write failed', {
        'writer': writer.toJS,
        'at': at.toJS,
      }, _bufferOf(data));

  /// Adds the first [length] bytes of [buffer] to [writer]'s file; returns the buffer,
  /// handed back.
  Future<JSArrayBuffer> writeBuffer(
    String writer,
    JSArrayBuffer buffer,
    int length,
    String path,
  ) async =>
      (await _call('writeBuffer', path, 'Write failed', {
            'writer': writer.toJS,
            'length': length.toJS,
          }, buffer))!
          as JSArrayBuffer;

  /// Puts [writer]'s file in the place of [target], or adds it to the target with [append].
  Future<void> commit(
    String writer,
    List<String> base,
    List<String> target,
    String path, {
    required bool append,
  }) => _call('commit', path, 'Write failed', {
    'writer': writer.toJS,
    'base': _segments(base),
    'path': _segments(target),
    'append': append.toJS,
  });

  /// Gives up [writer]: its file goes.
  Future<void> abort(String writer, String path) =>
      _call('abort', path, 'Write failed', {'writer': writer.toJS});
}

class _WorkerFailure implements Exception {
  _WorkerFailure(this.found, this.name, this.message);

  final String? found;
  final String name;
  final String message;
}
