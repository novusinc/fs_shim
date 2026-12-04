/// Many files open for writing at once, each given only a few bytes.
library;

import 'dart:typed_data';

import 'package:fs_shim/fs_opfs_web.dart';

import 'memory.dart' show phase, settle;
import 'shim.dart';

const count = int.fromEnvironment('SINKS', defaultValue: 4000);

void main() {
  test('many sinks', () async {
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
    await Future.wait([for (final sink in sinks) sink.close()]);
    final sizes = await Future.wait([
      for (var i = 0; i < count; i++) fs.file('/many/$i').stat(),
    ]);
    // ignore: avoid_print
    print(
      'MANY | $count files closed | ${sizes.where((s) => s.size == 100).length} of 100 B',
    );
    await dir.delete(recursive: true);
    await fs.file('/memory_warm').delete();
  }, timeout: const Timeout(Duration(minutes: 4)));
}
