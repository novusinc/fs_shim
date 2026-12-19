/// Writing the origin private file system through the writer worker: a file only ever
/// changes to whole content, writers of one file take turns, and nothing is written there
/// with `createWritable` (Safari leaves a copy of every file written with it on disk).
@TestOn('browser')
library;

import 'dart:async';
import 'dart:convert';
import 'dart:js_interop';
import 'dart:js_interop_unsafe';
import 'dart:typed_data';

import 'package:fs_shim/fs_opfs_web.dart';
import 'package:fs_shim/src/opfs/opfs_file_system.dart';
import 'package:fs_shim/src/opfs/opfs_fs.dart' show opfsPathSegments;
import 'package:fs_shim/src/opfs/opfs_write_buffer.dart';
import 'package:fs_shim/src/opfs/opfs_writer_worker.dart';
import 'package:test/test.dart';
import 'package:web/web.dart' as web;

const _mib = 1024 * 1024;

/// More than a sink keeps: once `flush` returns, it is in the temporary file.
const _written = 2 * OpfsWriteStreamSink.highWater;

/// The page's own writes, as for a folder outside the origin private file system.
class _PageFileSystem extends FileSystemOpfsImpl {
  @override
  Future<List<String>?> get workerBase async => null;
}

@JS('Function')
extension type _Function._(JSFunction _) implements JSFunction {
  external factory _Function(String count, String original, String body);
}

@JS('Worker')
extension type _Worker._(JSObject _) implements JSObject {
  external factory _Worker(String url);
  external set onmessage(JSFunction handler);
  external void postMessage(JSAny? message);
  external void terminate();
}

/// Opens a synchronous access handle on the file at [segments] in a worker of the test's
/// own, as another user of the file would; returns what lets it go (once it is let go), or null
/// where the browser refuses the handle.
Future<Future<void> Function()?> _holdOpen(List<String> segments) async {
  final source =
      """
(async () => {
  try {
    let directory = await navigator.storage.getDirectory();
    const path = ${jsonEncode(segments)};
    for (const name of path.slice(0, -1)) directory = await directory.getDirectoryHandle(name);
    globalThis.held = await (await directory.getFileHandle(path.at(-1))).createSyncAccessHandle();
    postMessage('held');
  } catch (error) {
    postMessage('refused');
  }
})();
onmessage = () => {
  globalThis.held.close();
  postMessage('released');
};
""";
  final url = web.URL.createObjectURL(
    web.Blob([source.toJS].toJS, web.BlobPropertyBag(type: 'text/javascript')),
  );
  final worker = _Worker(url);
  var answer = Completer<String>();
  worker.onmessage = ((_Message message) => answer.complete(message.data)).toJS;
  final held = await answer.future == 'held';
  web.URL.revokeObjectURL(url);
  if (!held) {
    worker.terminate();
    return null;
  }
  return () async {
    answer = Completer<String>();
    worker.postMessage(''.toJS);
    await answer.future;
    worker.terminate();
  };
}

extension type _Message._(JSObject _) implements JSObject {
  external String get data;
}

/// Counts the page's calls of `createWritable` while [body] runs.
Future<int> _createWritableCalls(Future<void> Function() body) async {
  final prototype =
      (globalContext['FileSystemFileHandle']! as JSObject)['prototype']!
          as JSObject;
  final original = prototype['createWritable']! as JSFunction;
  var calls = 0;
  // A function of the page's that counts, then calls the browser's on the same handle.
  final wrap = _Function(
    'count',
    'original',
    'return function(options) { count(); return original.call(this, options); }',
  );
  prototype['createWritable'] = wrap.callAsFunction(
    null,
    (() {
      calls++;
    }).toJS,
    original,
  );
  try {
    await body();
  } finally {
    prototype['createWritable'] = original;
  }
  return calls;
}

void main() {
  final fs = fileSystemOpfsWeb;
  late Directory dir;
  var count = 0;

  String unique() =>
      'writer_${DateTime.now().microsecondsSinceEpoch}_${count++}';

  setUp(() async {
    dir = fs.directory(fs.path.join(fs.path.separator, unique()));
    await dir.create(recursive: true);
  });
  tearDown(() async {
    if (await dir.exists()) await dir.delete(recursive: true);
  });

  File file(String name) => fs.file(fs.path.join(dir.path, name));

  Uint8List pattern(int length, [int seed = 0]) {
    final bytes = Uint8List(length);
    for (var i = 0; i < length; i++) {
      bytes[i] = (i * 31 + (i >> 12) + seed) & 0xff;
    }
    return bytes;
  }

  Uint8List filled(int length, int value) =>
      Uint8List(length)..fillRange(0, length, value);

  Uint8List joined(List<List<int>> chunks) {
    final builder = BytesBuilder(copy: false);
    chunks.forEach(builder.add);
    return builder.takeBytes();
  }

  /// Where [a] and [b] first differ (or the shorter ends); -1 if nowhere.
  int firstDifference(Uint8List a, Uint8List b) {
    for (var i = 0; i < a.length && i < b.length; i++) {
      if (a[i] != b[i]) return i;
    }
    return a.length == b.length ? -1 : (a.length < b.length ? a : b).length;
  }

  /// A file system rooted at a folder of the origin private file system of its own.
  Future<(FileSystem, web.FileSystemDirectoryHandle, String)> ownRoot() async {
    final name = unique();
    final root = await web.window.navigator.storage.getDirectory().toDart;
    final handle = await root
        .getDirectoryHandle(
          name,
          web.FileSystemGetDirectoryOptions(create: true),
        )
        .toDart;
    addTearDown(
      () => root
          .removeEntry(name, web.FileSystemRemoveOptions(recursive: true))
          .toDart,
    );
    return (
      FileSystemOpfsWeb.withRootHandle(
        FileSystemOpfsWebDirectoryHandle.fromJsObject(handle),
      ),
      handle,
      name,
    );
  }

  Future<List<String>> temporaryFiles(FileSystem fs) async {
    final folder = fs.directory(
      fs.path.join(fs.path.separator, opfsTemporaryDirectoryName),
    );
    if (!await folder.exists()) return [];
    return [await for (final entity in folder.list()) entity.path];
  }

  group('a write', () {
    test('replaces the file only when it is closed', () async {
      final target = file('a');
      for (final size in [3, _written]) {
        await target.writeAsString('old');
        final sink = target.openWrite();
        sink.add(filled(size, 65));
        await sink.flush();
        expect(
          await target.readAsString(),
          'old',
          reason: '$size bytes not yet there',
        );
        await sink.close();
        expect(await target.readAsBytes(), filled(size, 65));
      }
    });

    test('at a position puts bytes there, and is whole only when closed', () async {
      // What an MP4 writer does when the index goes first: a header, a space left for the index,
      // the data after it, then back into the space, and back to a size in the header.
      final target = file('a');
      await target.writeAsString('old');
      final head = filled(28, 1);
      final space = filled(1000, 2);
      final data = pattern(3 * _mib, 5);
      final sink = target.openWrite() as PositionalFileStreamSink;

      await sink.writeAt(0, head);
      await sink.writeAt(head.length, space);
      var at = head.length + space.length;
      for (var from = 0; from < data.length; from += _mib) {
        await sink.writeAt(
          at + from,
          Uint8List.sublistView(data, from, from + _mib),
        );
      }
      final index = filled(400, 7);
      final size = filled(8, 9);
      await sink.writeAt(head.length, index);
      await sink.writeAt(20, size);
      expect(await target.readAsString(), 'old', reason: 'not yet there');
      await sink.close();

      final expected = joined([head, space, data]);
      expected.setRange(head.length, head.length + index.length, index);
      expected.setRange(20, 28, size);
      expect(firstDifference(await target.readAsBytes(), expected), -1);
      expect(await temporaryFiles(fs), isEmpty);
    });

    test('with add: an add goes after the furthest byte written', () async {
      final target = file('a');
      final sink = target.openWrite() as PositionalFileStreamSink;

      sink.add([1, 2, 3, 4, 5, 6, 7, 8, 9, 10]);
      await sink.writeAt(2, [90, 91]);
      sink.add([11, 12]);
      await sink.writeAt(20, [40, 41]);
      sink.add([42]);
      await sink.close();

      expect(await target.readAsBytes(), [
        1, 2, 90, 91, 5, 6, 7, 8, 9, 10, 11, 12, //
        ...List.filled(8, 0), 40, 41, 42,
      ]);
    });

    test('that fails, or comes after the sink is closed, says so', () async {
      final target = file('a');
      final sink = target.openWrite() as PositionalFileStreamSink;
      await sink.writeAt(0, [1, 2, 3]);
      await sink.close();

      await expectLater(sink.writeAt(0, [9]), throwsStateError);
      await expectLater(
        (target.openWrite() as PositionalFileStreamSink).writeAt(-1, [1]),
        throwsRangeError,
      );
      expect(await target.readAsBytes(), [1, 2, 3]);
    });

    test(
      'where the page writes (no worker) is unsupported, before anything is written',
      () async {
        final page = _PageFileSystem();
        final target = page.file(page.path.join(dir.path, 'p'));
        final sink = target.openWrite() as PositionalFileStreamSink;

        await expectLater(sink.writeAt(0, [1, 2, 3]), throwsUnsupportedError);
        await sink.close();
      },
    );

    test('may reuse a buffer it added', () async {
      final target = file('a');
      final buffer = Uint8List.fromList([1, 2, 3]);

      final sink = target.openWrite();
      sink.add(buffer);
      buffer.fillRange(0, 3, 9);
      sink.add(buffer);
      await sink.close();

      expect(await target.readAsBytes(), [1, 2, 3, 9, 9, 9]);
    });

    test('keeps what is added in order, whatever the sizes', () async {
      const sizes = [
        1, 100, 64 * 1024, 7, 3 * _mib, 32 * 1024, 32 * 1024, 1, _mib, //
        63 * 1024, 2 * 1024, 5 * _mib, 3, _mib - 1, _mib + 1,
      ];
      final target = file('a');
      final expected = BytesBuilder();
      final sink = target.openWrite();
      // One list, filled again before each add: the sink copies what it is given.
      final source = Uint8List(5 * _mib);
      for (var round = 0; round < 2; round++) {
        for (final (i, size) in sizes.indexed) {
          source.setRange(0, size, pattern(size, round * 31 + i));
          final bytes = Uint8List.sublistView(source, 0, size);
          expected.add(bytes);
          sink.add(bytes);
          if (i % 3 == 0) await sink.flush();
          // Now and then the worker takes what waits.
          if (i % 4 == 0) {
            await Future<void>.delayed(const Duration(milliseconds: 5));
          }
        }
      }
      await sink.close();

      expect(
        firstDifference(await target.readAsBytes(), expected.takeBytes()),
        -1,
      );
    });

    test('of a long stream uses a few buffers again and again', () async {
      final made = OpfsWriteBuffer.made;
      final taken = OpfsWriteBuffer.taken;
      Stream<Uint8List> source() async* {
        for (var i = 0; i < 256; i++) {
          yield pattern(256 * 1024, i);
        }
      }

      final target = file('long');
      final sink = target.openWrite();
      await sink.addStream(source());
      await sink.close();

      expect(OpfsWriteBuffer.taken - taken, greaterThan(OpfsWriteBuffer.kept));
      expect(
        OpfsWriteBuffer.made - made,
        lessThanOrEqualTo(OpfsWriteBuffer.kept),
      );
      final written = await target.readAsBytes();
      expect(written.length, 64 * _mib);
      for (final i in [0, 100, 255]) {
        expect(
          firstDifference(
            Uint8List.sublistView(
              written,
              i * 256 * 1024,
              (i + 1) * 256 * 1024,
            ),
            pattern(256 * 1024, i),
          ),
          -1,
          reason: 'chunk $i',
        );
      }
    });

    test('given a few bytes takes no buffer, new or written before', () async {
      // A file that has been writing, and is now given little.
      final busy = file('busy').openWrite()..add(filled(_written, 1));
      await busy.flush();
      final taken = OpfsWriteBuffer.taken;
      busy.add(pattern(1000, 1));
      final sinks = [
        for (var i = 0; i < 20; i++)
          file('$i').openWrite()
            ..add(pattern(1000, i))
            ..add(pattern(1000, i)),
      ];
      await Future<void>.delayed(const Duration(milliseconds: 100));
      expect(OpfsWriteBuffer.taken, taken);

      await Future.wait([busy.close(), for (final sink in sinks) sink.close()]);

      expect(OpfsWriteBuffer.taken, taken);
      expect(await file('7').readAsBytes(), [
        ...pattern(1000, 7),
        ...pattern(1000, 7),
      ]);
      final written = await file('busy').readAsBytes();
      expect(written.length, _written + 1000);
      expect(written.sublist(_written), pattern(1000, 1));
    });

    test('keeps the bytes given to writeAsBytes', () async {
      final bytes = pattern(100);
      await file('a').writeAsBytes(bytes);
      expect(bytes, pattern(100));
    });

    test('given up leaves the file as it was, and makes none', () async {
      final existing = file('existing');
      await existing.writeAsString('old');
      final created = file('created');

      for (final target in [existing, created]) {
        for (final size in [3, _written]) {
          final sink = target.openWrite();
          sink.add(filled(size, 1));
          await sink.flush();
          // Into a buffer, where the worker has begun.
          sink.add(filled(size, 1));
          sink.addError(StateError('stop'));
          // Reported by close, never as unhandled, however long close is in coming.
          await Future<void>.delayed(const Duration(milliseconds: 10));
          await expectLater(sink.close(), throwsStateError);
        }
      }

      expect(await existing.readAsString(), 'old');
      expect(await created.exists(), isFalse);
    });

    test('of a source that fails fails addStream', () async {
      final sink = file('a').openWrite();

      await expectLater(
        sink.addStream(Stream<List<int>>.error(StateError('source'))),
        throwsStateError,
      );
      await sink.close();
    });

    test(
      'into a directory that is not there fails when it is closed',
      () async {
        for (final size in [1, 2 * _mib]) {
          final sink = fs.file(fs.path.join(dir.path, 'no', 'a')).openWrite();
          sink.add(filled(size, 1));
          await expectLater(sink.close(), throwsA(isA<FileSystemException>()));
          await expectLater(sink.done, throwsA(isA<FileSystemException>()));
        }
      },
    );

    test('of a large stream holds its source back', () async {
      const chunkSize = 256 * 1024;
      const chunks = 40;
      var pauses = 0;
      final source = StreamController<List<int>>(onPause: () => pauses++);
      for (var i = 0; i < chunks; i++) {
        source.add(pattern(chunkSize, i));
      }
      unawaited(source.close());

      final target = file('large');
      final sink = target.openWrite();
      await sink.addStream(source.stream);
      await sink.close();

      expect(pauses, greaterThan(0));
      final written = await target.readAsBytes();
      expect(written.length, chunks * chunkSize);
      for (var i = 0; i < chunks; i++) {
        expect(
          Uint8List.sublistView(written, i * chunkSize, (i + 1) * chunkSize),
          pattern(chunkSize, i),
          reason: 'chunk $i',
        );
      }
    });

    test('appends, through a sink and in one call, to what is there', () async {
      final target = file('a');
      await target.writeAsBytes(pattern(2 * _mib));

      final sink = target.openWrite(mode: FileMode.append);
      sink.add([1, 2]);
      await sink.close();
      await target.writeAsBytes(Uint8List.fromList([3]), mode: FileMode.append);

      final written = await target.readAsBytes();
      expect(written.length, 2 * _mib + 3);
      expect(written.sublist(0, 2 * _mib), pattern(2 * _mib));
      expect(written.sublist(2 * _mib), [1, 2, 3]);
    });

    test(
      'leaves the file free to be read, renamed and deleted until closed',
      () async {
        final target = file('a');
        await target.writeAsString('old');
        final sink = target.openWrite()..add(filled(_written, 2));
        await sink.flush();

        expect(await target.readAsString(), 'old');
        final other = await target.rename(file('b').path);
        await other.delete();
        await sink.close();

        expect(await target.readAsBytes(), filled(_written, 2));
      },
    );
    test('into a folder deleted meanwhile fails, and leaves it gone', () async {
      final sub = fs.directory(fs.path.join(dir.path, 'sub'));
      await sub.create();
      final sink = fs.file(fs.path.join(sub.path, 'a')).openWrite()
        ..add(filled(_written, 1));
      await sink.flush();

      await sub.delete(recursive: true);

      await expectLater(sink.close(), throwsA(isA<FileSystemException>()));
      expect(await sub.exists(), isFalse);
    });
  });

  group('writers of one file', () {
    test('at once all succeed, and the file is one of theirs whole', () async {
      final target = file('a');
      await Future.wait([
        for (var i = 0; i < 16; i++)
          () async {
            final sink = target.openWrite()..add(filled(100 * 1024, i));
            await sink.close();
          }(),
        for (var i = 16; i < 32; i++)
          target.writeAsBytes(filled(100 * 1024, i)),
      ]);

      final written = await target.readAsBytes();
      expect(written.length, 100 * 1024);
      expect(written.toSet(), hasLength(1));
    });

    test('appending at once keep every append', () async {
      final target = file('a');
      await target.writeAsBytes(filled(10, 0));

      await Future.wait([
        for (var i = 1; i <= 8; i++)
          target.writeAsBytes(filled(10, i), mode: FileMode.append),
        for (var i = 9; i <= 12; i++)
          () async {
            final sink = target.openWrite(mode: FileMode.append)
              ..add(filled(100 * 1024, i));
            await sink.close();
          }(),
      ]);

      final written = await target.readAsBytes();
      expect(written.length, 10 + 8 * 10 + 4 * 100 * 1024);
      expect(written.toSet(), {for (var i = 0; i <= 12; i++) i});
    });

    test('let a removal and a rename wait for a long write', () async {
      for (final then in <Future<void> Function(File)>[
        (target) => target.delete(),
        (target) async => target.rename(file('moved').path),
      ]) {
        final target = file('a');
        await target.writeAsString('old');
        final writing = target.writeAsBytes(filled(32 * _mib, 7));
        await Future<void>.delayed(const Duration(milliseconds: 10));
        await Future.wait([writing, then(target)]);
      }
    });

    test('wait for whoever holds the lock of the file', () async {
      final target = file('a');
      await target.writeAsString('old');
      final name = opfsLockName(opfsPathSegments(target.path));
      final held = Completer<void>();
      final release = Completer<JSAny?>();
      final holding = web.window.navigator.locks
          .request(
            name,
            ((web.Lock? _) {
              held.complete();
              return release.future.toJS;
            }).toJS,
          )
          .toDart;
      await held.future;

      var done = false;
      final writing = target.writeAsString('new').then((_) => done = true);
      // Wait until the write is queued for the lock, which proves it is waiting.
      Future<bool> queued() async {
        final snapshot = await web.window.navigator.locks.query().toDart;
        return snapshot.pending.toDart.any((lock) => lock.name == name);
      }

      while (!await queued()) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      expect(done, isFalse);
      expect(await target.readAsString(), 'old');

      release.complete(null);
      await writing;
      await holding;
      expect(await target.readAsString(), 'new');
    });
  });

  group('a read', () {
    test('gives up to 16 MiB in one piece, and more in 1 MiB pieces', () async {
      final target = file('large');
      await target.writeAsBytes(pattern(16 * _mib));
      expect(await target.openRead().toList(), hasLength(1));

      final bytes = pattern(20 * _mib + 5);
      await target.writeAsBytes(bytes);
      final pieces = await target.openRead().toList();
      expect(pieces.map((p) => p.length), [...List.filled(20, _mib), 5]);
      expect(joined(pieces), bytes);

      // A range of it of up to 16 MiB comes in one piece too.
      const start = 3 * _mib + 7;
      final range = await target.openRead(start, start + 16 * _mib).toList();
      expect(range, hasLength(1));
      expect(range.single, bytes.sublist(start, start + 16 * _mib));
      expect(await target.openRead(start, start).toList(), isEmpty);
      expect(await target.readAsBytes(), bytes);
    });

    test('that stops early can be followed by a write', () async {
      final target = file('large');
      await target.writeAsBytes(pattern(20 * _mib));

      await target.openRead().first;
      await target.writeAsString('after');

      expect(await target.readAsString(), 'after');
    });

    test(
      'of a file replaced or removed meanwhile gives what it began with',
      () async {
        final bytes = filled(40 * _mib, 5);
        for (final change in <Future<void> Function(File)>[
          (target) => target.writeAsString('small'),
          (target) async {
            final sink = target.openWrite()..add(filled(40 * _mib, 6));
            await sink.close();
          },
          (target) => target.delete(),
        ]) {
          final target = file('a');
          await target.writeAsBytes(bytes);
          final read = <List<int>>[];
          var changed = false;
          await for (final piece in target.openRead()) {
            read.add(piece);
            if (!changed) {
              changed = true;
              await change(target);
            }
          }

          expect(joined(read), bytes);
        }
      },
    );
  });

  group('files', () {
    test('are copied, and renamed over another keeping their time', () async {
      final bytes = pattern(4 * _mib);
      final source = file('source');
      await source.writeAsBytes(bytes);
      final other = file('other');
      await other.writeAsString('in the way');

      final copy = await source.copy(file('copy').path);
      expect(await copy.readAsBytes(), bytes);

      final modified = (await source.stat()).modified;
      await Future<void>.delayed(const Duration(milliseconds: 1100));
      final moved = await source.rename(other.path);
      expect(await source.exists(), isFalse);
      expect(await other.readAsBytes(), bytes);
      expect((await moved.stat()).modified, modified);
    });

    test('are never written with createWritable', () async {
      final calls = await _createWritableCalls(() async {
        final a = file('a');
        await a.writeAsString('one');
        await a.writeAsString('two', mode: FileMode.append);
        final sink = a.openWrite()..add(filled(2 * _mib, 1));
        await sink.close();
        final appended = a.openWrite(mode: FileMode.append)..add([1]);
        await appended.close();
        await a.copy(file('b').path);
        await file('b').rename(file('c').path);
        final sub = fs.directory(fs.path.join(dir.path, 'sub'));
        await sub.create();
        await fs.file(fs.path.join(sub.path, 'd')).writeAsString('d');
        await sub.rename(fs.path.join(dir.path, 'moved'));
        await file('c').delete();
      });
      expect(calls, 0);
    });

    test('outside the private file system are written from the page', () async {
      final page = _PageFileSystem();
      File paged(String name) => page.file(page.path.join(dir.path, name));

      final calls = await _createWritableCalls(() async {
        final a = paged('a');
        await a.writeAsString('one');
        await a.writeAsString(' two', mode: FileMode.append);
        final taken = OpfsWriteBuffer.taken;
        final sink = paged('b').openWrite()..add(filled(_mib, 1));
        await sink.flush();
        sink.add(filled(_mib, 1));
        await sink.close();
        // Without the worker there is nothing to hand a buffer to.
        expect(OpfsWriteBuffer.taken, taken);
        await paged('b').copy(paged('c').path);
        await paged('c').rename(paged('d').path);
      });

      expect(calls, greaterThan(0));
      expect(await paged('a').readAsString(), 'one two');
      expect(await paged('d').readAsBytes(), filled(2 * _mib, 1));
    });
  });

  group('the temporary folder', () {
    test('is not listed, and empty after writes done and given up', () async {
      final (own, _, _) = await ownRoot();
      File at(String name) => own.file(own.path.join(own.path.separator, name));

      await at('a').writeAsString('a');
      final sink = at('b').openWrite()..add(filled(2 * _mib, 1));
      await sink.close();
      final givenUp = at('c').openWrite()..add(filled(_written, 1));
      await givenUp.flush();
      givenUp.addError(StateError('stop'));
      await expectLater(givenUp.close(), throwsStateError);
      await expectLater(
        own
            .file(own.path.join(own.path.separator, 'no', 'd'))
            .writeAsString('d'),
        throwsA(isA<FileSystemException>()),
      );

      final listed = [
        await for (final e in own.directory(own.path.separator).list())
          own.path.basename(e.path),
      ];
      expect(listed, unorderedEquals(['a', 'b']));
      expect(await temporaryFiles(own), isEmpty);
    });

    test('loses what a stopped worker left to a later write', () async {
      final (own, _, _) = await ownRoot();
      File at(String name) => own.file(own.path.join(own.path.separator, name));
      // A write whose worker stops, as when its page closes in the middle of it.
      final sink = at('a').openWrite()..add(filled(_written, 1));
      await sink.flush();
      OpfsWriterWorker.instance.stopForTest();
      await expectLater(sink.close(), throwsA(isA<FileSystemException>()));
      final left = await temporaryFiles(own);
      expect(left, hasLength(1));

      await Future<void>.delayed(const Duration(milliseconds: 1500));
      final before = OpfsWriterWorker.abandonedAfter;
      addTearDown(() => OpfsWriterWorker.abandonedAfter = before);
      OpfsWriterWorker.abandonedAfter = const Duration(seconds: 1);
      await at('b').writeAsString('b');

      while ((await temporaryFiles(own)).contains(left.single)) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
    });
  });

  group('handles', () {
    setUp(() {
      final before = OpfsWriterWorker.handleLimit;
      addTearDown(() => OpfsWriterWorker.handleLimit = before);
    });

    /// The names of the temporary file locks held.
    Future<List<String>> temporaryLocks() async {
      final snapshot = await web.window.navigator.locks.query().toDart;
      return [
        for (final lock in snapshot.held.toDart)
          if (lock.name.startsWith('fs_shim_temporary:')) lock.name,
      ];
    }

    test(
      'are never more than the limit, however many files are written',
      () async {
        OpfsWriterWorker.handleLimit = 4;
        await OpfsWriterWorker.instance.mostOpenHandles();

        await Future.wait([
          for (var i = 0; i < 100; i++)
            file('$i').writeAsBytes(pattern(100, i)),
        ]);
        // Streamed files given more in turn: put aside, and opened again where they were.
        final sinks = [for (var i = 0; i < 20; i++) file('s$i').openWrite()];
        for (var round = 0; round < 3; round++) {
          for (final (i, sink) in sinks.indexed) {
            sink.add(pattern(100 * 1024, i + round));
          }
          await Future<void>.delayed(const Duration(milliseconds: 50));
        }
        await Future.wait([for (final sink in sinks) sink.close()]);

        expect(
          await OpfsWriterWorker.instance.mostOpenHandles(),
          inInclusiveRange(1, 4),
        );
        for (var i = 0; i < 100; i += 33) {
          expect(await file('$i').readAsBytes(), pattern(100, i));
        }
        for (var i = 0; i < 20; i += 7) {
          expect(
            await file('s$i').readAsBytes(),
            joined([for (var r = 0; r < 3; r++) pattern(100 * 1024, i + r)]),
          );
        }
        expect(await temporaryLocks(), isEmpty);
      },
    );

    test('of one let appends, copies and streams take turns', () async {
      OpfsWriterWorker.handleLimit = 1;
      final target = file('a');
      await target.writeAsBytes(filled(10, 0));
      final source = file('source');
      await source.writeAsBytes(pattern(2 * _mib));

      await Future.wait([
        for (var i = 1; i <= 6; i++)
          target.writeAsBytes(filled(10, i), mode: FileMode.append),
        for (var i = 7; i <= 9; i++)
          () async {
            final sink = target.openWrite(mode: FileMode.append)
              ..add(filled(_written, i));
            await sink.close();
          }(),
        for (var i = 0; i < 4; i++) source.copy(file('copy$i').path),
      ]);

      expect((await target.readAsBytes()).length, 70 + 3 * _written);
      expect(await file('copy3').readAsBytes(), pattern(2 * _mib));
    });

    test(
      'of one let streams opened at once go on while both stay open',
      () async {
        OpfsWriterWorker.handleLimit = 1;
        final sinks = [
          for (var i = 1; i <= 3; i++)
            file('s$i').openWrite()..add(filled(_written, i)),
        ];
        // None closes before all of them have written.
        await Future.wait([for (final sink in sinks) sink.flush()]);
        await Future.wait([for (final sink in sinks) sink.close()]);

        expect(await file('s3').readAsBytes(), filled(_written, 3));
      },
    );

    test(
      'of streamed files keep a lock on them until they are in place',
      () async {
        final first = file('first').openWrite()..add(filled(_written, 1));
        await first.flush();
        // Its handle open.
        expect(await temporaryLocks(), hasLength(1));

        OpfsWriterWorker.handleLimit = 1;
        final second = file('second').openWrite()..add(filled(_written, 2));
        await second.flush();
        // The first one's handle put aside.
        expect(await temporaryLocks(), hasLength(2));

        await first.close();
        await second.close();
        expect(await temporaryLocks(), isEmpty);
        expect(await file('first').readAsBytes(), filled(_written, 1));
        expect(await file('second').readAsBytes(), filled(_written, 2));
      },
    );

    test(
      'put aside, in another page, keep their file from the sweep',
      () async {
        final (own, _, ownName) = await ownRoot();
        File at(String name) =>
            own.file(own.path.join(own.path.separator, name));
        final sink = at('a').openWrite()..add(filled(_written, 1));
        await sink.flush();
        OpfsWriterWorker.instance.stopForTest();
        await expectLater(sink.close(), throwsA(isA<FileSystemException>()));
        final left = (await temporaryFiles(own)).single;

        // Held as a writer of another page holds a file it put aside.
        final release = Completer<JSAny?>();
        final holding = web.window.navigator.locks
            .request(
              opfsTemporaryLockName([ownName], own.path.basename(left)),
              ((web.Lock? _) => release.future.toJS).toJS,
            )
            .toDart;
        await Future<void>.delayed(const Duration(milliseconds: 1500));
        final before = OpfsWriterWorker.abandonedAfter;
        addTearDown(() => OpfsWriterWorker.abandonedAfter = before);
        OpfsWriterWorker.abandonedAfter = const Duration(seconds: 1);
        await at('b').writeAsString('b');
        await Future<void>.delayed(const Duration(milliseconds: 500));
        expect(await temporaryFiles(own), contains(left));

        release.complete(null);
        await holding;
        OpfsWriterWorker.instance.stopForTest();
        await at('c').writeAsString('c');
        while ((await temporaryFiles(own)).contains(left)) {
          await Future<void>.delayed(const Duration(milliseconds: 20));
        }
      },
    );
  });

  group('the writer worker', () {
    test(
      'once stopped fails what it was writing, and the next write starts another',
      () async {
        final (own, _, _) = await ownRoot();
        final target = own.file(own.path.join(own.path.separator, 'a'));
        await target.writeAsString('old');
        final sink = target.openWrite()..add(filled(_written, 1));
        await sink.flush();

        OpfsWriterWorker.instance.stopForTest();
        sink.add(filled(_written, 2));
        await expectLater(sink.close(), throwsA(isA<FileSystemException>()));

        expect(await target.readAsString(), 'old');
        await target.writeAsString('new');
        expect(await target.readAsString(), 'new');
      },
    );

    test('fails a write the browser refuses, with why', () async {
      final before = OpfsWriterWorker.handleLimit;
      addTearDown(() => OpfsWriterWorker.handleLimit = before);
      OpfsWriterWorker.handleLimit = 1;
      final (own, _, ownName) = await ownRoot();
      File at(String name) => own.file(own.path.join(own.path.separator, name));
      final refused = at('a').openWrite()..add(filled(_written, 1));
      await refused.flush();
      final other = at('b').openWrite()..add(filled(_written, 2));
      await other.flush();
      // Another holder takes the file whose handle the worker put aside (the other file's
      // handle is the worker's, and refused to the holder): the worker cannot have it back.
      final releases = <Future<void> Function()>[];
      for (final path in await temporaryFiles(own)) {
        final release = await _holdOpen([
          ownName,
          opfsTemporaryDirectoryName,
          own.path.basename(path),
        ]);
        if (release != null) releases.add(release);
      }
      addTearDown(
        () => Future.wait([for (final release in releases) release()]),
      );
      expect(releases, hasLength(1));

      refused.add(filled(_written, 1));
      await expectLater(
        refused.close(),
        throwsA(
          isA<FileSystemException>()
              .having((e) => e.status, 'status', 16)
              // The browser's own explanation follows the operation.
              .having(
                (e) => e.message,
                'message',
                matches(r'^Write failed: .+'),
              ),
        ),
      );
      await other.close();
      expect(await at('a').exists(), isFalse);
      expect(await at('b').readAsBytes(), filled(_written, 2));
    });

    test('reports the browser errors as file system exceptions', () {
      FileSystemException of(String name) =>
          opfsWriterException(null, name, 'why', '/a', 'Write failed');

      expect(of('QuotaExceededError').status, 28);
      expect(of('NoModificationAllowedError').status, 16);
      expect(of('SomethingElse').status, 5);
      expect('${of('SomethingElse')}', contains('SomethingElse'));
    });
  });
}
