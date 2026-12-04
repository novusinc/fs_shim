/// Writes, reads and copies a large file, marking each phase for a memory sampler.
library;

import 'dart:async';
import 'dart:js_interop';
import 'dart:js_interop_unsafe';
import 'dart:typed_data';

import 'package:fs_shim/fs_opfs_web.dart';
import 'package:fs_shim/src/opfs/opfs_writer_worker.dart';

import 'shim.dart';

const mib = 1024 * 1024;
const size = int.fromEnvironment('MEMORY_MIB', defaultValue: 256);

// Only Chrome can be made to collect (--expose-gc).
void collect() {
  if (globalContext.has('gc')) globalContext.callMethod('gc'.toJS);
}

/// Collects the page's and the worker's garbage, and lets memory settle.
Future<void> settle() async {
  for (var i = 0; i < 3; i++) {
    collect();
    await OpfsWriterWorker.instance.collect();
    await Future<void>.delayed(const Duration(milliseconds: 700));
  }
}

Future<void> phase(String name, Future<void> Function() body) async {
  await settle();
  await report('MARK | before $name');
  await body();
  await report('MARK | $name');
}

void main() {
  test('memory', () async {
    final fs = fileSystemOpfsWeb;
    final dir = fs.directory('/memory');
    await dir.create(recursive: true);
    final file = fs.file('/memory/a');
    await file.writeAsString('warm up the worker');
    await file.readAsString();
    if (const bool.fromEnvironment('EXP_GC')) {
      Timer.periodic(const Duration(milliseconds: 20), (_) => collect());
    }
    final chunk = Uint8List(256 * 1024);
    Stream<Uint8List> source() async* {
      for (var i = 0; i < size * 4; i++) {
        yield chunk;
      }
    }

    await phase('write', () async {
      final sink = file.openWrite();
      await sink.addStream(source());
      await sink.close();
    });
    await phase('read', () async {
      var got = 0;
      await for (final piece in file.openRead()) {
        got += piece.length;
      }
      expect(got, size * mib);
    });
    await phase('copy', () => file.copy('/memory/b'));
    await dir.delete(recursive: true);
  });
}
