/// Reads a large file in a page loaded after it was written, so that nothing the writing
/// left is counted; with `-DCOPY=true`, copies it instead.
library;

import 'dart:typed_data';

import 'package:fs_shim/fs_opfs_web.dart';
import 'package:web/web.dart' as web;

import 'memory.dart' show mib, phase, size;
import 'shim.dart';

const copying = bool.fromEnvironment('COPY');

Future<void> main() async {
  final fs = fileSystemOpfsWeb;
  final file = fs.file('/reread');
  if (!web.window.location.search.contains('read')) {
    final chunk = Uint8List(256 * 1024);
    final sink = file.openWrite();
    await sink.addStream(Stream.fromIterable(List.filled(size * 4, chunk)));
    await sink.close();
    web.window.location.replace('index.html?read');
    return;
  }
  test('reread', () async {
    await report('SAMPLE');
    for (var round = 1; round <= 3; round++) {
      if (copying) {
        await phase('copy $round', () => file.copy('/recopy'));
        continue;
      }
      await phase('read $round', () async {
        var got = 0;
        await for (final piece in file.openRead()) {
          got += piece.length;
        }
        expect(got, size * mib);
      });
    }
    await file.delete();
    if (copying) await fs.file('/recopy').delete();
  });
  await runAll();
}
