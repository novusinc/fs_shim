/// Many files open for writing at once, each given only a few bytes.
library;

import 'dart:typed_data';

import 'package:fs_shim/fs_opfs_web.dart';

import 'memory.dart' show phase, settle;
import 'shim.dart';

const count = int.fromEnvironment('SINKS', defaultValue: 1000);

void main() {
  test('many sinks', () async {
    final fs = fileSystemOpfsWeb;
    final dir = fs.directory('/many');
    await dir.create(recursive: true);
    await fs.file('/many/warm').writeAsString('warm');
    final sinks = <FileStreamSink>[];
    await phase('open $count sinks', () async {
      for (var i = 0; i < count; i++) {
        sinks.add(fs.file('/many/$i').openWrite()..add(Uint8List(100)..fillRange(0, 100, 1)));
      }
      await settle();
    });
    await Future.wait([for (final sink in sinks) sink.close()]);
    final sizes = await Future.wait([for (var i = 0; i < count; i++) fs.file('/many/$i').stat()]);
    // ignore: avoid_print
    print('MANY | $count sinks closed | ${sizes.where((s) => s.size == 100).length} files of 100 B');
    await dir.delete(recursive: true);
  });
}
