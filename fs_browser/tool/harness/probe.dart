/// Records what the OPFS file system does in situations a user could notice, so two
/// versions of it can be compared line by line. It asserts nothing.
library;

import 'dart:async';
import 'dart:math';
import 'dart:typed_data';

import 'package:fs_shim/fs_opfs_web.dart';

import 'shim.dart';

const big = 4 * 1024 * 1024;

void main() {
  final fs = fileSystemOpfsWeb;
  var n = 0;

  File f(Directory d, String name) => fs.file(fs.path.join(d.path, name));
  Uint8List bytes(int length, [int value = 65]) =>
      Uint8List(length)..fillRange(0, length, value);
  Future<void> tick() =>
      Future<void>.delayed(const Duration(milliseconds: 250));

  String short(Object error) {
    final text = '$error'.replaceAll(RegExp(r'\s+'), ' ');
    return text
        .substring(0, min(80, text.length))
        .replaceAll(RegExp(r'probe_\d+_\d+'), 'dir');
  }

  Future<String> attempt(Future<Object?> Function() body) async {
    try {
      final result = await body().timeout(const Duration(seconds: 5));
      return result is String ? result : 'ok';
    } catch (e) {
      return 'threw ${short(e)}';
    }
  }

  Future<String> state(File file) => attempt(() async {
    if (!await file.exists()) return 'absent';
    final content = await file.readAsBytes();
    if (content.length > 20) {
      return '${content.length} bytes of ${content.toSet().map(String.fromCharCode).join()}';
    }
    return '"${String.fromCharCodes(content)}"';
  });

  void probe(String name, Future<String> Function(Directory d) body) {
    test(name, () async {
      final dir = fs.directory(
        '/probe_${DateTime.now().microsecondsSinceEpoch}_${n++}',
      );
      await dir.create(recursive: true);
      final unhandled = <String>[];
      final done = Completer<String>();
      // Not awaited: an error nobody handles in it must not end the probe.
      unawaited(
        runZonedGuarded(() async {
          try {
            done.complete(await body(dir).timeout(const Duration(seconds: 20)));
          } catch (e) {
            done.complete('threw ${short(e)}');
          }
        }, (e, s) => unhandled.add(short(e))),
      );
      var result = await done.future;
      await tick();
      if (unhandled.isNotEmpty) {
        result = '$result [unhandled: ${unhandled.first}]';
      }
      // ignore: avoid_print
      print('PROBE | $name | $result');
      try {
        await dir.delete(recursive: true);
      } catch (_) {}
    });
  }

  for (final (label, size) in [('small', 3), ('large', big)]) {
    probe('$label: new file before close', (d) async {
      final t = f(d, 't');
      final sink = t.openWrite()..add(bytes(size));
      await tick();
      final before = await state(t);
      await sink.close();
      return 'before: $before; after: ${await state(t)}';
    });

    probe('$label: existing content before close', (d) async {
      final t = f(d, 't');
      await t.writeAsString('old');
      final sink = t.openWrite()..add(bytes(size));
      await tick();
      final before = await state(t);
      await sink.close();
      return 'before: $before; after: ${await state(t)}';
    });

    probe('$label: delete the file while its sink is open', (d) async {
      final t = f(d, 't');
      await t.writeAsString('old');
      final sink = t.openWrite()..add(bytes(size));
      await tick();
      final deleted = await attempt(() => t.delete());
      final closed = await attempt(() => sink.close());
      return 'delete: $deleted; close: $closed; after: ${await state(t)}';
    });

    probe('$label: rename the file while its sink is open', (d) async {
      final t = f(d, 't');
      final other = f(d, 'u');
      await t.writeAsString('old');
      final sink = t.openWrite()..add(bytes(size));
      await tick();
      final renamed = await attempt(() => t.rename(other.path));
      final closed = await attempt(() => sink.close());
      return 'rename: $renamed; close: $closed; t: ${await state(t)}; u: ${await state(other)}';
    });

    probe('$label: rename another file onto one whose sink is open', (d) async {
      final t = f(d, 't');
      final other = f(d, 'u');
      await t.writeAsString('old');
      await other.writeAsString('other');
      final sink = t.openWrite()..add(bytes(size));
      await tick();
      final renamed = await attempt(() => other.rename(t.path));
      final closed = await attempt(() => sink.close());
      return 'rename: $renamed; close: $closed; t: ${await state(t)}; u: ${await state(other)}';
    });

    probe('$label: delete the folder while a sink in it is open', (d) async {
      final sub = fs.directory(fs.path.join(d.path, 'sub'));
      await sub.create();
      final t = fs.file(fs.path.join(sub.path, 't'));
      final sink = t.openWrite()..add(bytes(size));
      await tick();
      final deleted = await attempt(() => sub.delete(recursive: true));
      final closed = await attempt(() => sink.close());
      return 'delete: $deleted; close: $closed; after: ${await state(t)}';
    });

    probe('$label: a sink never closed, then delete', (d) async {
      final t = f(d, 't');
      await t.writeAsString('old');
      t.openWrite().add(bytes(size));
      await tick();
      final deleted = await attempt(() => t.delete());
      return 'delete: $deleted; after: ${await state(t)}';
    });

    probe('$label: append sink, another append meanwhile', (d) async {
      final t = f(d, 't');
      await t.writeAsString('a');
      final sink = t.openWrite(mode: FileMode.append)..add(bytes(size, 99));
      await tick();
      final other = await attempt(
        () => t.writeAsString('b', mode: FileMode.append),
      );
      final closed = await attempt(() => sink.close());
      return 'other: $other; close: $closed; after: ${await state(t)}';
    });

    probe('$label: two append sinks', (d) async {
      final t = f(d, 't');
      await t.writeAsString('a');
      final one = t.openWrite(mode: FileMode.append)..add(bytes(size, 98));
      final two = t.openWrite(mode: FileMode.append)..add(bytes(size, 99));
      await tick();
      final first = await attempt(() => one.close());
      final second = await attempt(() => two.close());
      return 'closes: $first / $second; after: ${await state(t)}';
    });

    probe('$label: two write sinks', (d) async {
      final t = f(d, 't');
      final one = t.openWrite()..add(bytes(size, 98));
      final two = t.openWrite()..add(bytes(size, 99));
      await tick();
      final first = await attempt(() => one.close());
      final second = await attempt(() => two.close());
      return 'closes: $first / $second; after: ${await state(t)}';
    });

    probe('$label: write in one call while a sink is open', (d) async {
      final t = f(d, 't');
      final sink = t.openWrite()..add(bytes(size, 98));
      await tick();
      final other = await attempt(() => t.writeAsString('mid'));
      final closed = await attempt(() => sink.close());
      return 'other: $other; close: $closed; after: ${await state(t)}';
    });

    probe('$label: openRead chunks', (d) async {
      final t = f(d, 't');
      await t.writeAsBytes(bytes(size));
      final chunks = await t.openRead().toList();
      return 'first ${chunks.first.length} bytes, ${chunks.length == 1 ? 'one chunk' : 'several chunks'}';
    });

    probe('$label: overwritten while being read', (d) async {
      final t = f(d, 't');
      await t.writeAsBytes(bytes(size));
      var got = 0;
      final finished = Completer<String>();
      late StreamSubscription<Uint8List> sub;
      var overwritten = false;
      sub = t.openRead().listen(
        (chunk) {
          got += chunk.length;
          if (!overwritten) {
            overwritten = true;
            sub.pause(t.writeAsString('new').then((_) => tick()));
          }
        },
        onError: (Object e) {
          if (!finished.isCompleted) {
            finished.complete('error after $got bytes: ${short(e)}');
          }
        },
        onDone: () {
          if (!finished.isCompleted) finished.complete('done with $got bytes');
        },
      );
      try {
        return await finished.future;
      } finally {
        await sub.cancel();
      }
    });
  }

  probe('openRead, file deleted before listening', (d) async {
    final t = f(d, 't');
    await t.writeAsString('abc');
    final stream = t.openRead();
    await t.delete();
    return attempt(() async => 'read ${(await stream.toList()).length} chunks');
  });

  probe('rename and the modified time', (d) async {
    final t = f(d, 't');
    await t.writeAsString('abc');
    final before = (await t.stat()).modified;
    await Future<void>.delayed(const Duration(milliseconds: 1200));
    final moved = await t.rename(f(d, 'u').path) as File;
    final after = (await moved.stat()).modified;
    return after == before ? 'kept' : 'changed';
  });

  probe('rename onto an existing file', (d) async {
    final t = f(d, 't');
    final u = f(d, 'u');
    await t.writeAsString('t');
    await u.writeAsString('u');
    final renamed = await attempt(() => t.rename(u.path));
    return '$renamed; t: ${await state(t)}; u: ${await state(u)}';
  });

  probe('rename into another folder', (d) async {
    final sub = fs.directory(fs.path.join(d.path, 'sub'));
    await sub.create();
    final t = f(d, 't');
    await t.writeAsString('t');
    final u = fs.file(fs.path.join(sub.path, 'u'));
    final renamed = await attempt(() => t.rename(u.path));
    return '$renamed; t: ${await state(t)}; u: ${await state(u)}';
  });

  probe('copy a file onto itself', (d) async {
    final t = f(d, 't');
    await t.writeAsString('abc');
    final copied = await attempt(() => t.copy(t.path));
    return '$copied; after: ${await state(t)}';
  });

  probe('writeAsString, append', (d) async {
    final t = f(d, 't');
    await t.writeAsString('abc');
    await t.writeAsString('def', mode: FileMode.append);
    return state(t);
  });

  probe('two appends in one call at once', (d) async {
    final t = f(d, 't');
    await t.writeAsString('a');
    final both = await attempt(
      () => Future.wait([
        t.writeAsString('b', mode: FileMode.append),
        t.writeAsString('c', mode: FileMode.append),
      ]),
    );
    return '$both; after: ${await state(t)}';
  });

  probe('a missing folder: flush then close', (d) async {
    final sink = f(d, 'no/t').openWrite()..add(bytes(3));
    final flushed = await attempt(() => sink.flush());
    final closed = await attempt(() => sink.close());
    return 'flush: $flushed; close: $closed';
  });

  for (final (label, count) in [('small', 1), ('large', 8)]) {
    probe('a missing folder: addStream of a $label stream then close', (
      d,
    ) async {
      final sink = f(d, 'no/t').openWrite();
      final added = await attempt(
        () => sink.addStream(
          Stream.fromIterable(List.generate(count, (_) => bytes(512 * 1024))),
        ),
      );
      final closed = await attempt(() => sink.close());
      return 'addStream: $added; close: $closed';
    });
  }

  probe('addError then close', (d) async {
    final t = f(d, 't');
    final sink = t.openWrite()..add(bytes(3));
    sink.addError(StateError('mine'));
    await tick();
    final closed = await attempt(() => sink.close());
    final doneResult = await attempt(() => sink.done);
    return 'close: $closed; done: $doneResult; after: ${await state(t)}';
  });

  probe('add after close', (d) async {
    final t = f(d, 't');
    final sink = t.openWrite()..add(bytes(3));
    await sink.close();
    final added = await attempt(() async => sink.add(bytes(3, 90)));
    return 'add: $added; after: ${await state(t)}';
  });

  probe('timing: 5000 writes of 40 bytes to a sink', (d) async {
    final t = f(d, 't');
    final watch = Stopwatch()..start();
    final sink = t.openWrite();
    final line = bytes(40);
    for (var i = 0; i < 5000; i++) {
      sink.add(line);
      if (i % 10 == 0) await Future<void>.value();
    }
    await sink.close();
    return '${watch.elapsedMilliseconds} ms, ${(await t.stat()).size} bytes';
  });

  probe('timing: 2000 writeAsString of a small file', (d) async {
    final watch = Stopwatch()..start();
    for (var i = 0; i < 300; i++) {
      await f(d, 't').writeAsString('hello $i');
    }
    return '300 writes in ${watch.elapsedMilliseconds} ms';
  });
}
