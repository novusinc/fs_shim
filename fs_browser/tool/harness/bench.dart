/// Times the OPFS file system through its public API, so versions of it can be compared.
/// Every line is `BENCH | name | median milliseconds`.
library;

import 'dart:async';
import 'dart:typed_data';

import 'package:fs_shim/fs_opfs_web.dart';

import 'shim.dart';

const kib = 1024;
const mib = 1024 * 1024;

/// The size of the largest rows, in MiB (smaller in Safari, which keeps its files in the person's profile).
const bigMib = int.fromEnvironment('BIG_MIB', defaultValue: 256);

/// To measure some rows again: parts of their names, separated by `;`.
const only = String.fromEnvironment('ONLY');

/// Rounds of every row, where more than a row's own are wanted.
const roundsWanted = int.fromEnvironment('ROUNDS');

void main() {
  final fs = fileSystemOpfsWeb;
  var count = 0;

  /// Runs [body] [rounds] times after [prepare], and prints the median time per unit.
  void bench(
    String name,
    Future<void> Function(Directory dir, int round) body, {
    Future<void> Function(Directory dir)? prepare,
    int rounds = 5,
    int units = 1,
  }) {
    if (only.isNotEmpty && !only.split(';').any(name.contains)) return;
    final runs = roundsWanted > 0 ? roundsWanted : rounds;
    test(name, () async {
      final dir = fs.directory(
        '/bench_${DateTime.now().microsecondsSinceEpoch}_${count++}',
      );
      await dir.create(recursive: true);
      try {
        await prepare?.call(dir);
        final times = <int>[];
        for (var round = 0; round < runs; round++) {
          final watch = Stopwatch()..start();
          await body(dir, round);
          times.add(watch.elapsedMicroseconds);
        }
        times.sort();
        final ms = times[runs ~/ 2] / 1000 / units;
        // ignore: avoid_print
        print('BENCH | $name | ${ms.toStringAsFixed(ms < 10 ? 2 : 0)}');
      } finally {
        await dir.delete(recursive: true);
      }
    }, timeout: const Timeout(Duration(minutes: 4)));
  }

  File f(Directory dir, String name) => fs.file(fs.path.join(dir.path, name));
  Uint8List bytes(int length) => Uint8List(length)..fillRange(0, length, 7);

  Future<void> sinkWrite(
    File file,
    int pieces,
    int size, {
    Future<void> Function()? between,
    FileMode mode = FileMode.write,
  }) async {
    final piece = bytes(size);
    final sink = file.openWrite(mode: mode);
    for (var i = 0; i < pieces; i++) {
      sink.add(piece);
      if (between != null) await between();
    }
    await sink.close();
  }

  Future<void> streamWrite(File file, int pieces, int size) async {
    final sink = file.openWrite();
    Stream<Uint8List> source() async* {
      final piece = bytes(size);
      for (var i = 0; i < pieces; i++) {
        yield piece;
      }
    }

    await sink.addStream(source());
    await sink.close();
  }

  Future<int> readAll(File file, [int? start, int? end]) async {
    var got = 0;
    await for (final chunk in file.openRead(start, end)) {
      got += chunk.length;
    }
    return got;
  }

  for (final (label, size) in [('100 B', 100), ('4 KiB', 4 * kib)]) {
    bench(
      'write: sink, one file of $label (per file, 200 files)',
      (d, r) async {
        for (var i = 0; i < 200; i++) {
          await sinkWrite(f(d, 'f$i'), 1, size);
        }
      },
      rounds: 3,
      units: 200,
    );
  }
  bench('write: sink, 1 add of 1 MiB', (d, r) => sinkWrite(f(d, 'a'), 1, mib));
  bench(
    'write: sink, 1 add of 64 MiB',
    (d, r) => sinkWrite(f(d, 'a'), 1, 64 * mib),
    rounds: 3,
  );
  bench(
    'write: sink, 1,000 adds of 40 B',
    (d, r) => sinkWrite(f(d, 'a'), 1000, 40),
  );
  bench(
    'write: sink, 20,000 adds of 40 B',
    (d, r) => sinkWrite(f(d, 'a'), 20000, 40),
    rounds: 3,
  );
  bench(
    'write: sink, 300 adds of 4 KiB, a turn of the event loop between',
    (d, r) => sinkWrite(
      f(d, 'a'),
      300,
      4 * kib,
      between: () => Future<void>.delayed(Duration.zero),
    ),
    rounds: 3,
  );
  bench('write: sink, 200 x (add 64 KiB, await flush)', (d, r) async {
    final piece = bytes(64 * kib);
    final sink = f(d, 'a').openWrite();
    for (var i = 0; i < 200; i++) {
      sink.add(piece);
      await sink.flush();
    }
    await sink.close();
  }, rounds: 3);
  bench(
    'write: addStream, 16 MiB in 256 KiB',
    (d, r) => streamWrite(f(d, 'a'), 64, 256 * kib),
  );
  bench(
    'write: addStream, $bigMib MiB in 256 KiB',
    (d, r) => streamWrite(f(d, 'a'), bigMib * 4, 256 * kib),
    rounds: 3,
  );
  bench(
    'write: sink, append 100 B to 16 MiB',
    (d, r) => sinkWrite(f(d, 'a'), 1, 100, mode: FileMode.append),
    prepare: (d) => f(d, 'a').writeAsBytes(bytes(16 * mib)),
  );

  bench(
    'call: writeAsBytes 100 B (per file, 200 files)',
    (d, r) async {
      for (var i = 0; i < 200; i++) {
        await f(d, 'f$i').writeAsBytes(bytes(100));
      }
    },
    rounds: 3,
    units: 200,
  );
  bench(
    'call: writeAsBytes 16 MiB',
    (d, r) => f(d, 'a').writeAsBytes(bytes(16 * mib)),
  );
  bench(
    'call: append 100 B to 16 MiB',
    (d, r) => f(d, 'a').writeAsBytes(bytes(100), mode: FileMode.append),
    prepare: (d) => f(d, 'a').writeAsBytes(bytes(16 * mib)),
  );
  for (final (label, size) in [('100 B', 100), ('64 MiB', 64 * mib)]) {
    final times = size == 100 ? 100 : 2;
    bench(
      'call: rename $label (per rename)',
      (d, r) async {
        var file = f(d, 'a');
        for (var i = 0; i < times; i++) {
          file =
              await file.rename(f(d, file.path.endsWith('a') ? 'b' : 'a').path)
                  as File;
        }
      },
      prepare: (d) => f(d, 'a').writeAsBytes(bytes(size)),
      rounds: size == 100 ? 3 : 1,
      units: times,
    );
    bench(
      'call: copy $label (per copy)',
      (d, r) async {
        final copies = size == 100 ? 100 : 1;
        for (var i = 0; i < copies; i++) {
          await f(d, 'a').copy(f(d, 'c').path);
        }
      },
      prepare: (d) => f(d, 'a').writeAsBytes(bytes(size)),
      rounds: 3,
      units: size == 100 ? 100 : 1,
    );
  }

  for (final (label, size, reads) in <(String, int, int)>[
    ('100 B', 100, 200),
    ('64 KiB', 64 * kib, 100),
    ('1 MiB', mib, 20),
    ('16 MiB', 16 * mib, 2),
    ('$bigMib MiB', bigMib * mib, 1),
  ]) {
    bench(
      'read: openRead $label (per read)',
      (d, r) async {
        for (var i = 0; i < reads; i++) {
          if (await readAll(f(d, 'a')) != size) throw StateError('short');
        }
      },
      prepare: (d) => f(d, 'a').writeAsBytes(bytes(size)),
      rounds: 3,
      units: reads,
    );
  }
  bench(
    'read: openRead 4 KiB from the end of $bigMib MiB (per read)',
    (d, r) async {
      for (var i = 0; i < 5; i++) {
        if (await readAll(f(d, 'a'), bigMib * mib - 4 * kib, bigMib * mib) !=
            4 * kib) {
          throw StateError('short');
        }
      }
    },
    prepare: (d) => f(d, 'a').writeAsBytes(bytes(bigMib * mib)),
    rounds: 3,
    units: 5,
  );
}
