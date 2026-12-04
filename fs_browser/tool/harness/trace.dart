/// Reads and copies a large file again and again, reporting where it stops.
library;

import 'dart:async';
import 'dart:typed_data';

import 'package:fs_shim/fs_opfs_web.dart';

import 'shim.dart';

const mib = 1024 * 1024;

void main() {
  test('trace', () async {
    final fs = fileSystemOpfsWeb;
    final dir = fs.directory('/trace');
    await dir.create(recursive: true);
    final file = fs.file('/trace/a');
    final chunk = Uint8List(mib);
    final sink = file.openWrite();
    await sink.addStream(Stream.fromIterable(List.filled(1024, chunk)));
    await sink.close();
    var at = 'start', moved = DateTime.now(), told = false;
    final watch = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!told && DateTime.now().difference(moved).inSeconds >= 5) {
        told = true;
        unawaited(report('STALL | $at'));
      }
    });
    void progress(String where) {
      at = where;
      moved = DateTime.now();
    }

    for (var i = 0; i < 6; i++) {
      progress('read $i, 0');
      var got = 0, pieces = 0;
      await for (final piece in file.openRead()) {
        got += piece.length;
        pieces++;
        progress('read $i, $got bytes, $pieces pieces');
      }
      await report('TRACE | read $i | $got bytes in $pieces pieces');
      progress('copy $i');
      await file.copy('/trace/b');
      await report('TRACE | copy $i | ${(await fs.file('/trace/b').stat()).size} bytes');
    }
    watch.cancel();
    await dir.delete(recursive: true);
  }, timeout: const Timeout(Duration(minutes: 4)));
}
