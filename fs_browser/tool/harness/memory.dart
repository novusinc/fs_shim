/// Writes, reads and copies a large file, marking each phase for a memory sampler.
library;

import 'dart:typed_data';

import 'package:fs_shim/fs_opfs_web.dart';

import 'shim.dart';

const mib = 1024 * 1024;
const size = int.fromEnvironment('MEMORY_MIB', defaultValue: 256);

Future<void> mark(String name) async {
  await Future<void>.delayed(const Duration(milliseconds: 1500));
  await report('MARK | $name');
  await Future<void>.delayed(const Duration(milliseconds: 1500));
}

void main() {
  test('memory', () async {
    final fs = fileSystemOpfsWeb;
    final dir = fs.directory('/memory');
    await dir.create(recursive: true);
    final file = fs.file('/memory/a');
    await mark('idle');
    final chunk = Uint8List(256 * 1024);
    Stream<Uint8List> source() async* {
      for (var i = 0; i < size * 4; i++) {
        await Future<void>.delayed(Duration.zero);
        yield chunk;
      }
    }

    final sink = file.openWrite();
    await sink.addStream(source());
    await sink.close();
    await mark('written');
    var got = 0;
    await for (final piece in file.openRead()) {
      got += piece.length;
    }
    expect(got, size * mib);
    await mark('read');
    await file.copy('/memory/b');
    await mark('copied');
    await dir.delete(recursive: true);
  });
}
