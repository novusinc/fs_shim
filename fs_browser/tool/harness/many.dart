/// Many files open for writing at once, each given only a few bytes.
library;

import 'dart:async';
import 'dart:typed_data';

import 'package:fs_shim/fs_opfs_web.dart';
// The worker is asked how it is.
import 'package:fs_shim/src/opfs/opfs_writer_worker.dart';

import 'memory.dart' show phase, settle;
import 'shim.dart';

const count = int.fromEnvironment('SINKS', defaultValue: 4000);

void main() {
  test('many sinks', () async {
    await report('SAMPLE');
    final fs = fileSystemOpfsWeb;
    final dir = fs.directory('/many');
    await dir.create(recursive: true);
    final sinks = <FileStreamSink>[];
    await phase('open $count files', () async {
      for (var i = 0; i < count; i++) {
        sinks.add(
          fs.file('/many/$i').openWrite()
            ..add(Uint8List(100)..fillRange(0, 100, 1)),
        );
      }
      // Held open while memory is looked at.
      await settle(replaceWorker: false);
    });
    final watch = Stopwatch()..start();
    var closed = 0, looked = 0, beats = 0;
    final beat = Timer.periodic(const Duration(seconds: 1), (_) {
      final at = watch.elapsedMilliseconds;
      unawaited(
        report(
          'MANY | beat ${++beats} at $at ms, $closed closed, $looked looked at',
        ),
      );
      unawaited(
        // ignore: invalid_use_of_visible_for_testing_member
        OpfsWriterWorker.instance.mostOpenHandles().then(
          (most) => report(
            'MANY | the worker answers at $at ms, $most handles open at most',
          ),
        ),
      );
    });
    await Future.wait([
      for (final sink in sinks)
        sink.close().then((_) {
          if (++closed % 100 == 0) {
            unawaited(
              report(
                'MANY | $closed closed after ${watch.elapsedMilliseconds} ms',
              ),
            );
          }
        }),
    ]);
    await report('MANY | all closed');
    final sizes = await Future.wait([
      for (var i = 0; i < count; i++)
        fs.file('/many/$i').stat().then((stat) {
          looked++;
          return stat;
        }),
    ]);
    beat.cancel();
    // ignore: avoid_print
    print(
      'MANY | $count files closed | ${sizes.where((s) => s.size == 100).length} of 100 B',
    );
    await dir.delete(recursive: true);
    await fs.file('/memory_warm').delete();
  }, timeout: const Timeout(Duration(minutes: 4)));
}
