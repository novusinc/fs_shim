/// Harder contention on one file: many writers, long writes, removal and rename meanwhile.
// A page reports each line it prints (shim.dart).
// ignore_for_file: avoid_print
library;

import 'dart:async';
import 'dart:typed_data';

import 'package:fs_shim/fs_opfs_web.dart';

import 'shim.dart';

const mib = 1024 * 1024;

void main() {
  final fs = fileSystemOpfsWeb;
  var n = 0;
  Uint8List bytes(int length, [int value = 65]) =>
      Uint8List(length)..fillRange(0, length, value);

  void race(
    String name,
    int rounds,
    Future<String?> Function(
      File t,
      Future<void> Function(Future<Object?> Function()) call,
    )
    body,
  ) {
    test(name, () async {
      final dir = fs.directory(
        '/hard_${DateTime.now().microsecondsSinceEpoch}_${n++}',
      );
      await dir.create(recursive: true);
      var failed = 0, total = 0;
      String? first;
      final wrong = <String, int>{};
      for (var round = 0; round < rounds; round++) {
        final t = fs.file(fs.path.join(dir.path, 't$round'));
        await t.writeAsBytes(bytes(10, 48));
        final calls = <Future<void>>[];
        Future<void> call(Future<Object?> Function() f) {
          total++;
          final done = () async {
            try {
              await f().timeout(const Duration(seconds: 30));
            } catch (e) {
              failed++;
              first ??= '$e'.replaceAll('\n', ' ');
            }
          }();
          calls.add(done);
          return done;
        }

        final problem = await body(t, call);
        if (problem != null) wrong[problem] = (wrong[problem] ?? 0) + 1;
      }
      await dir.delete(recursive: true);
      final why = first == null
          ? ''
          : ' | ${first!.substring(0, first!.length < 100 ? first!.length : 100)}';
      final bad = wrong.isEmpty
          ? 'results right'
          : 'WRONG ${wrong.entries.map((e) => '${e.value}x ${e.key}').join(', ')}';
      print('HARD | $name | $failed of $total calls failed; $bad$why');
    });
  }

  Future<void> sink(
    File t,
    Uint8List content, [
    FileMode mode = FileMode.write,
  ]) async {
    final s = t.openWrite(mode: mode)..add(content);
    await s.close();
  }

  Future<String?> whole(File t) async {
    if (!await t.exists()) return null;
    return (await t.readAsBytes()).toSet().length == 1
        ? null
        : 'a file of mixed content';
  }

  race('32 sinks closed at once', 10, (t, call) async {
    await Future.wait([
      for (var i = 0; i < 32; i++) call(() => sink(t, bytes(1024, 65 + i))),
    ]);
    return whole(t);
  });
  race('8 sinks of 8 MiB closed at once', 4, (t, call) async {
    await Future.wait([
      for (var i = 0; i < 8; i++) call(() => sink(t, bytes(8 * mib, 65 + i))),
    ]);
    return whole(t);
  });
  race('32 writeAsBytes at once', 10, (t, call) async {
    await Future.wait([
      for (var i = 0; i < 32; i++)
        call(() => t.writeAsBytes(bytes(1024, 65 + i))),
    ]);
    return whole(t);
  });
  race('8 one-call appends at once', 10, (t, call) async {
    await Future.wait([
      for (var i = 0; i < 8; i++)
        call(() => t.writeAsBytes(bytes(10, 65 + i), mode: FileMode.append)),
    ]);
    final length = (await t.readAsBytes()).length;
    return length == 90 ? null : 'appends lost: $length of 90 bytes';
  });
  race('8 sinks appending 2 MiB at once', 4, (t, call) async {
    await Future.wait([
      for (var i = 0; i < 8; i++)
        call(() => sink(t, bytes(2 * mib, 65 + i), FileMode.append)),
    ]);
    final length = (await t.readAsBytes()).length;
    return length == 10 + 16 * mib
        ? null
        : 'appends lost: ${(length - 10) ~/ mib} of 16 MiB';
  });
  race('removed while 32 MiB is being written over it', 6, (t, call) async {
    final writing = call(() => t.writeAsBytes(bytes(32 * mib)));
    await Future<void>.delayed(const Duration(milliseconds: 15));
    await Future.wait([writing, call(() => t.delete())]);
    return whole(t);
  });
  race('renamed while 32 MiB is being written over it', 6, (t, call) async {
    final writing = call(() => t.writeAsBytes(bytes(32 * mib)));
    await Future<void>.delayed(const Duration(milliseconds: 15));
    await Future.wait([writing, call(() => t.rename('${t.path}_moved'))]);
    return null;
  });
  race('8 sinks closed while 32 MiB is being written', 4, (t, call) async {
    final writing = call(() => t.writeAsBytes(bytes(32 * mib)));
    await Future<void>.delayed(const Duration(milliseconds: 15));
    await Future.wait([
      writing,
      for (var i = 0; i < 8; i++) call(() => sink(t, bytes(1024, 66 + i))),
    ]);
    return whole(t);
  });
}
