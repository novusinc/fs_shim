/// Asking about a file does not hold up the event loop: on a device that is the UI thread,
/// and a loop over many files with blocking calls keeps it until the loop ends.
@TestOn('vm')
library;

import 'dart:async';
import 'dart:io' as io;

import 'package:fs_shim/fs_io.dart';
import 'package:test/test.dart';

/// Whether the event loop ran something else before [call] finished.
Future<bool> _letsOtherEventsRun(Future<Object?> Function() call) async {
  var ran = false;
  Timer.run(() => ran = true);
  await call();
  return ran;
}

void main() {
  late io.Directory temp;

  setUp(() async {
    temp = await io.Directory.systemTemp.createTemp('fs_shim_nonblocking_');
    await io.File('${temp.path}/file').writeAsString('x');
  });
  tearDown(() => temp.delete(recursive: true));

  test('exists, stat and type give the event loop a turn', () async {
    final path = '${temp.path}/file';
    final calls = <String, Future<Object?> Function()>{
      'exists': () => fileSystemIo.file(path).exists(),
      'stat': () => fileSystemIo.file(path).stat(),
      'type': () => fileSystemIo.type(path),
      'isFile': () => fileSystemIo.isFile(path),
      'isDirectory': () => fileSystemIo.isDirectory(path),
      'isLink': () => fileSystemIo.isLink(path),
    };

    for (final MapEntry(:key, :value) in calls.entries) {
      expect(await _letsOtherEventsRun(value), isTrue, reason: key);
    }
  });
}
