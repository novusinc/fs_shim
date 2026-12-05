/// Writers of one file finishing at the same moment: how many calls fail, over many rounds.
// A page reports each line it prints (shim.dart).
// ignore_for_file: avoid_print
library;

import 'dart:async';
import 'dart:typed_data';

import 'package:fs_shim/fs_opfs_web.dart';

import 'shim.dart';

void main() {
  final fs = fileSystemOpfsWeb;
  var n = 0;
  Uint8List bytes(int length, [int value = 65]) =>
      Uint8List(length)..fillRange(0, length, value);

  Future<void> Function() sink(File t, int size, int value) => () async {
    final s = t.openWrite()..add(bytes(size, value));
    await s.close();
  };
  Future<void> Function() whole(File t, int size, int value) =>
      () => t.writeAsBytes(bytes(size, value));
  Future<void> Function() append(File t, int value) =>
      () => t.writeAsBytes(bytes(10, value), mode: FileMode.append);

  void race(
    String name,
    int rounds,
    List<Future<void> Function()> Function(File t) calls,
  ) {
    test(name, () async {
      final dir = fs.directory(
        '/race_${DateTime.now().microsecondsSinceEpoch}_${n++}',
      );
      await dir.create(recursive: true);
      var failed = 0, total = 0, broken = 0;
      String? first;
      for (var round = 0; round < rounds; round++) {
        final t = fs.file(fs.path.join(dir.path, 't$round'));
        await t.writeAsBytes(bytes(10, 48));
        await Future.wait([
          for (final call in calls(t))
            () async {
              total++;
              try {
                await call().timeout(const Duration(seconds: 20));
              } catch (e) {
                failed++;
                first ??= '$e'.replaceAll('\n', ' ');
              }
            }(),
        ]);
        // Whatever failed, the file must be one writer's whole content or the old one.
        try {
          if ((await t.readAsBytes()).toSet().length != 1) broken++;
        } catch (_) {
          broken++;
        }
        await t.delete().catchError((Object _) => t);
      }
      await dir.delete(recursive: true);
      final why = first == null
          ? ''
          : ' | ${first!.substring(0, first!.length < 110 ? first!.length : 110)}';
      print(
        'RACE | $name | $failed of $total calls failed; $broken broken files$why',
      );
    });
  }

  race(
    '2 sinks of 1 KiB closed at once',
    100,
    (t) => [sink(t, 1024, 65), sink(t, 1024, 66)],
  );
  race(
    '8 sinks of 1 KiB closed at once',
    25,
    (t) => [for (var i = 0; i < 8; i++) sink(t, 1024, 65 + i)],
  );
  race(
    '2 sinks of 2 MiB closed at once',
    20,
    (t) => [sink(t, 2 * 1024 * 1024, 65), sink(t, 2 * 1024 * 1024, 66)],
  );
  race(
    '2 writeAsBytes of 1 KiB at once',
    100,
    (t) => [whole(t, 1024, 65), whole(t, 1024, 66)],
  );
  race(
    'a sink of 1 KiB closed during a writeAsBytes of 8 MiB',
    20,
    (t) => [whole(t, 8 * 1024 * 1024, 65), sink(t, 1024, 66)],
  );
  test('a sink closed while the file is being read', () async {
    final dir = fs.directory(
      '/race_read_${DateTime.now().microsecondsSinceEpoch}',
    );
    await dir.create(recursive: true);
    var writesFailed = 0, readsFailed = 0;
    String? first;
    const rounds = 10;
    for (var round = 0; round < rounds; round++) {
      final t = fs.file(fs.path.join(dir.path, 't$round'));
      await t.writeAsBytes(bytes(40 * 1024 * 1024, 67));
      final started = Completer<void>();
      final read = () async {
        try {
          await for (final _ in t.openRead()) {
            if (!started.isCompleted) started.complete();
            await Future<void>.delayed(const Duration(milliseconds: 20));
          }
        } catch (e) {
          readsFailed++;
          first ??= '$e'.replaceAll('\n', ' ');
        } finally {
          if (!started.isCompleted) started.complete();
        }
      }();
      await started.future;
      try {
        await sink(t, 1024, 66)();
      } catch (e) {
        writesFailed++;
        first ??= '$e'.replaceAll('\n', ' ');
      }
      await read;
    }
    await dir.delete(recursive: true);
    final why = first == null
        ? ''
        : ' | ${first!.substring(0, first!.length < 110 ? first!.length : 110)}';
    print(
      'RACE | a sink closed while the file is being read (40 MiB) | $writesFailed of $rounds writes failed; $readsFailed of $rounds reads failed$why',
    );
  });

  race('2 one-call appends at once', 50, (t) => [append(t, 48), append(t, 48)]);
}
