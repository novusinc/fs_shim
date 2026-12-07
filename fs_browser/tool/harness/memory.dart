/// Writes, reads and copies a large file, marking each phase for the runner's memory
/// sampler.
library;

import 'dart:async';
import 'dart:js_interop';
import 'dart:js_interop_unsafe';
import 'dart:typed_data';

import 'package:fs_shim/fs_opfs_web.dart';
// The writer worker is replaced between phases, to drop what it has not collected.
import 'package:fs_shim/src/opfs/opfs_writer_worker.dart';

import 'shim.dart';

const mib = 1024 * 1024;
const size = int.fromEnvironment('MEMORY_MIB', defaultValue: 256);

/// The size of the chunks the written stream gives.
const chunkSize = int.fromEnvironment('CHUNK_KIB', defaultValue: 256) * 1024;

/// Lets memory settle before a phase: the page collects where the browser can be made to
/// (Chrome with --expose-gc), and, with [replaceWorker], a new writer worker starts (none
/// may have a file open).
Future<void> settle({bool replaceWorker = true}) async {
  if (replaceWorker) {
    // ignore: invalid_use_of_visible_for_testing_member
    OpfsWriterWorker.instance.stopForTest();
    await fileSystemOpfsWeb.file('/memory_warm').writeAsString('warm');
  }
  for (var i = 0; i < 3; i++) {
    if (globalContext.has('gc')) globalContext.callMethod('gc'.toJS);
    await Future<void>.delayed(const Duration(milliseconds: 700));
  }
}

/// Runs [body] between the marks the runner measures [name] by.
Future<void> phase(
  String name,
  Future<void> Function() body, {
  bool replaceWorker = true,
}) async {
  await settle(replaceWorker: replaceWorker);
  await report('MARK | before $name');
  await body();
  await report('MARK | $name');
}

void main() {
  test('memory', () async {
    await report('SAMPLE');
    final fs = fileSystemOpfsWeb;
    final dir = fs.directory('/memory');
    await dir.create(recursive: true);
    final file = fs.file('/memory/a');
    await file.writeAsString('warm up');
    await file.readAsString();
    final chunk = Uint8List(chunkSize);
    Stream<Uint8List> source() async* {
      for (var i = 0; i < size * mib ~/ chunkSize; i++) {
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
    await fs.file('/memory_warm').delete();
  }, timeout: const Timeout(Duration(minutes: 4)));
}
