/// What other operations see while a large file is being copied.
library;

import 'dart:async';
import 'dart:typed_data';

import 'package:fs_shim/fs_opfs_web.dart';

import 'shim.dart';

const mib = 1024 * 1024;

void main() {
  final fs = fileSystemOpfsWeb;
  var n = 0;

  Future<String> outcome(Future<Object?> call) async {
    try {
      await call;
      return 'ok';
    } catch (e) {
      final text = '$e';
      return 'failed (${text.substring(0, text.length < 90 ? text.length : 90)})';
    }
  }

  void during(String name, Future<Object?> Function(Directory dir, File source) other) {
    test(name, () async {
      final dir = fs.directory('/during_${n++}');
      final inner = fs.directory('${dir.path}/inner');
      await inner.create(recursive: true);
      final source = fs.file('${inner.path}/a');
      await source.writeAsBytes(Uint8List(256 * mib));
      final copy = outcome(source.copy('${dir.path}/copy'));
      await Future<void>.delayed(const Duration(milliseconds: 40));
      final watch = Stopwatch()..start();
      final result = await outcome(other(inner, source));
      final waited = watch.elapsedMilliseconds;
      // ignore: avoid_print
      print('DURING | $name | $result after $waited ms; the copy ${await copy}');
      await dir.delete(recursive: true);
    });
  }

  during('delete the source', (dir, source) => source.delete());
  during('delete the folder of the source', (dir, source) => dir.delete(recursive: true));
  during('rename the folder of the source', (dir, source) => dir.rename('${dir.path}_moved'));
  during('write over the source', (dir, source) => source.writeAsString('new'));
  during('copy the source again', (dir, source) => source.copy('${dir.path}/second'));
  during('read the start of the source', (dir, source) => source.openRead(0, 10).drain<void>());
}
