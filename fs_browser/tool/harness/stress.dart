/// Many writes at once, in pieces of every size, some given up, now and then with the
/// writer worker stopped: every file whole, and nothing left waiting.
library;

import 'dart:async';
import 'dart:math';
import 'dart:typed_data';

import 'package:fs_shim/fs_opfs_web.dart';
// The worker is stopped as a failing one would be.
import 'package:fs_shim/src/opfs/opfs_writer_worker.dart';

import 'shim.dart';

const rounds = int.fromEnvironment('ROUNDS', defaultValue: 300);
const mib = 1024 * 1024;

void main() {
  test('stress', () async {
    final fs = fileSystemOpfsWeb;
    final dir = fs.directory('/stress');
    await dir.create(recursive: true);
    final seed = DateTime.now().millisecondsSinceEpoch & 0x7fffffff;
    final random = Random(seed);
    const sizes = [1, 100, 5000, 64 * 1024, 100 * 1024, mib - 1, mib, 3 * mib];
    var files = 0, givenUp = 0, stops = 0, failedByStop = 0;
    final where = <int, String>{};
    var moved = DateTime.now();
    var stalled = false;
    final watch = Timer.periodic(const Duration(seconds: 2), (_) {
      if (!stalled && DateTime.now().difference(moved).inSeconds > 20) {
        stalled = true;
        unawaited(report('STALL | seed $seed | ${where.values.join('; ')}'));
        unawaited(report('DONE'));
      }
    });

    for (var round = 0; round < rounds && !stalled; round++) {
      var stopped = false;
      final stop = random.nextInt(25) == 0;
      Future<void> one(int i) async {
        final file = fs.file('/stress/$i');
        final sink = file.openWrite();
        final expected = BytesBuilder();
        try {
          final adds = 1 + random.nextInt(8);
          for (var a = 0; a < adds; a++) {
            final size = random.nextBool()
                ? sizes[random.nextInt(sizes.length)]
                : random.nextInt(2 * mib);
            final bytes = Uint8List(size)
              ..fillRange(0, size, 1 + (round + a) % 250);
            expected.add(bytes);
            where[i] = 'round $round sink $i: add $a of $size';
            sink.add(bytes);
            bytes.fillRange(0, size, 0);
            switch (random.nextInt(4)) {
              case 0:
                where[i] = 'round $round sink $i: flush after add $a';
                await sink.flush();
              case 1:
                where[i] = 'round $round sink $i: delay after add $a';
                await Future<void>.delayed(
                  Duration(milliseconds: random.nextInt(4)),
                );
              default:
            }
            moved = DateTime.now();
          }
          if (random.nextInt(10) == 0) {
            givenUp++;
            sink.addError(StateError('give up'));
            where[i] = 'round $round sink $i: close after giving up';
            try {
              await sink.close();
              await report(
                'ERROR | seed $seed round $round: a given up write closed',
              );
            } on StateError catch (_) {}
            if (await file.exists()) {
              await report(
                'ERROR | seed $seed round $round: a given up write left a file',
              );
            }
          } else {
            where[i] = 'round $round sink $i: close';
            await sink.close();
            where[i] = 'round $round sink $i: read back';
            final got = await file.readAsBytes();
            final want = expected.takeBytes();
            var different = got.length != want.length;
            for (var at = 0; !different && at < got.length; at++) {
              different = got[at] != want[at];
            }
            if (different) {
              await report(
                'ERROR | seed $seed round $round sink $i: wrong content, ${got.length} of ${want.length}',
              );
            }
            await file.delete();
            files++;
          }
        } on FileSystemException catch (e) {
          if (!stopped) {
            await report('ERROR | seed $seed round $round sink $i: $e');
          }
          failedByStop++;
          where[i] = 'round $round sink $i: close after a failure';
          try {
            await sink.close();
          } catch (_) {}
          if (await file.exists()) await file.delete();
        }
        where.remove(i);
        moved = DateTime.now();
      }

      final writing = Future.wait([
        for (var i = 0; i < 1 + random.nextInt(4); i++) one(i),
      ]);
      if (stop) {
        await Future<void>.delayed(Duration(milliseconds: random.nextInt(30)));
        stopped = true;
        stops++;
        // ignore: invalid_use_of_visible_for_testing_member
        OpfsWriterWorker.instance.stopForTest();
      }
      await writing;
      if (round % 50 == 49) await report('STRESS | round ${round + 1} done');
    }
    watch.cancel();
    // ignore: avoid_print
    print(
      'STRESS | seed $seed | $files files right, $givenUp given up, $stops stops of the worker ($failedByStop writes failed by them)',
    );
    await dir.delete(recursive: true);
  }, timeout: const Timeout(Duration(minutes: 4)));
}
