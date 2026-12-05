/// What reading costs, and what a caller then pays for the bytes it is given: passing them
/// on, reading each in Dart, or copying them into a list of its own.
library;

import 'dart:typed_data';

import 'package:fs_shim/fs_opfs_web.dart';

import 'shim.dart';

const mib = 1024 * 1024;
const big = int.fromEnvironment('BIG_MIB', defaultValue: 64);
const rounds = int.fromEnvironment('ROUNDS', defaultValue: 5);

void main() {
  final fs = fileSystemOpfsWeb;
  var count = 0;

  void bench(String name, int size, Future<void> Function(File file) body) {
    test(name, () async {
      final dir = fs.directory('/readcost_${count++}');
      await dir.create(recursive: true);
      final file = fs.file('${dir.path}/a');
      await file.writeAsBytes(Uint8List(size)..fillRange(0, size, 3));
      final times = <int>[];
      for (var r = 0; r < rounds; r++) {
        final watch = Stopwatch()..start();
        await body(file);
        times.add(watch.elapsedMicroseconds);
      }
      times.sort();
      final ms = times[rounds ~/ 2] / 1000;
      // ignore: avoid_print
      print('BENCH | $name | ${ms.toStringAsFixed(ms < 10 ? 2 : 0)}');
      await dir.delete(recursive: true);
    });
  }

  for (final size in [mib, 16 * mib, big * mib]) {
    final label = '${size ~/ mib} MiB';
    bench('openRead $label, bytes not looked at', size, (file) async {
      await for (final _ in file.openRead()) {}
    });
    bench('openRead $label, every byte read in Dart', size, (file) async {
      var sum = 0;
      await for (final piece in file.openRead()) {
        for (var i = 0; i < piece.length; i++) {
          sum += piece[i];
        }
      }
      if (sum != 3 * size) throw StateError('sum $sum');
    });
    bench('openRead $label, copied into a list of its own', size, (file) async {
      await for (final piece in file.openRead()) {
        if (Uint8List.fromList(piece).length != piece.length) {
          throw StateError('copy');
        }
      }
    });
    bench(
      'openRead $label, taken 64 bytes at a time (as an MD5 hash takes it)',
      size,
      (file) async {
        final block = Uint8List(64);
        var blocks = 0;
        await for (final piece in file.openRead()) {
          for (var at = 0; at + 64 <= piece.length; at += 64) {
            block.setRange(0, 64, piece, at);
            blocks++;
          }
        }
        if (blocks != size ~/ 64 || block[0] != 3) {
          throw StateError('blocks $blocks');
        }
      },
    );
    bench('readAsBytes $label', size, (file) async {
      if ((await file.readAsBytes()).length != size) throw StateError('short');
    });
  }
  bench('openRead $big MiB piped into openWrite of another file', big * mib, (
    file,
  ) async {
    final sink = fs.file('${file.parent.path}/b').openWrite();
    await sink.addStream(file.openRead());
    await sink.close();
  });
}
