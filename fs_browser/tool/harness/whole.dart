/// Whole-file reads: what they return while the file is replaced, and how long they take.
// A page reports each line it prints (shim.dart).
// ignore_for_file: avoid_print
library;

import 'dart:async';
import 'dart:typed_data';

import 'package:fs_shim/fs_opfs_web.dart';

import 'shim.dart';

void main() {
  final fs = fileSystemOpfsWeb;
  const size = 16 * 1024 * 1024;

  test('readAsBytes while replaced', () async {
    final dir = fs.directory('/whole_${DateTime.now().microsecondsSinceEpoch}');
    await dir.create(recursive: true);
    final outcomes = <String, int>{};
    for (var round = 0; round < 40; round++) {
      final t = fs.file(fs.path.join(dir.path, 't'));
      await t.writeAsBytes(Uint8List(size)..fillRange(0, size, 67));
      final read = () async {
        try {
          final got = await t.readAsBytes();
          final values = <int>{
            for (var i = 0; i < got.length; i += 4096) got[i],
          };
          return values.length > 1
              ? 'MIXED ${values.toList()..sort()}'
              : values.first == 67
              ? 'all old'
              : values.first == 90
              ? 'all new'
              : 'all ${values.first}';
        } catch (e) {
          return 'error';
        }
      }();
      await Future<void>.delayed(Duration(milliseconds: round % 20));
      try {
        final sink = t.openWrite()
          ..add(Uint8List(1024)..fillRange(0, 1024, 90));
        await sink.close();
      } catch (_) {}
      final result = await read;
      outcomes[result] = (outcomes[result] ?? 0) + 1;
    }
    await dir.delete(recursive: true);
    print(
      'READ | readAsBytes of 16 MiB, replaced at 40 moments | ${outcomes.entries.map((e) => '${e.value}x ${e.key}').join('; ')}',
    );
  });

  for (final (label, bytes, reads) in [
    ('100 B', 100, 200),
    ('64 KiB', 64 * 1024, 100),
    ('1 MiB', 1024 * 1024, 20),
    ('64 MiB', 64 * 1024 * 1024, 2),
  ]) {
    test('time readAsBytes $label', () async {
      final dir = fs.directory(
        '/wholet_${DateTime.now().microsecondsSinceEpoch}',
      );
      await dir.create(recursive: true);
      final t = fs.file(fs.path.join(dir.path, 't'));
      await t.writeAsBytes(Uint8List(bytes));
      final times = <int>[];
      for (var r = 0; r < 5; r++) {
        final watch = Stopwatch()..start();
        for (var i = 0; i < reads; i++) {
          if ((await t.readAsBytes()).length != bytes) {
            throw StateError('short');
          }
        }
        times.add(watch.elapsedMicroseconds);
      }
      times.sort();
      await dir.delete(recursive: true);
      print(
        'BENCH | readAsBytes $label | ${(times[2] / 1000 / reads).toStringAsFixed(2)}',
      );
    });
  }
}
