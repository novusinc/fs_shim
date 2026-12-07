/// A file replaced while it is being read in pieces: what the reader ends up with.
// A page reports each line it prints (shim.dart).
// ignore_for_file: avoid_print
library;

import 'dart:async';
import 'dart:typed_data';

import 'package:fs_shim/fs_opfs_web.dart';

import 'shim.dart';

void main() {
  final fs = fileSystemOpfsWeb;
  const size = 40 * 1024 * 1024;
  var n = 0;
  for (final (label, replacement) in [
    ('by a 1 KiB file', 1024),
    ('by another 40 MiB file', size),
  ]) {
    for (final how in ['openWrite', 'writeAsBytes']) {
      test('$label $how', () async {
        final dir = fs.directory(
          '/rr_${DateTime.now().microsecondsSinceEpoch}_${n++}',
        );
        await dir.create(recursive: true);
        final outcomes = <String, int>{};
        for (var round = 0; round < 4; round++) {
          final t = fs.file(fs.path.join(dir.path, 't$round'));
          await t.writeAsBytes(Uint8List(size)..fillRange(0, size, 67));
          final started = Completer<void>();
          var old = 0, fresh = 0;
          final values = <int>{};
          final read = () async {
            try {
              await for (final chunk in t.openRead()) {
                for (var i = 0; i < chunk.length; i += 4096) {
                  chunk[i] == 67 ? old++ : fresh++;
                  values.add(chunk[i]);
                }
                if (!started.isCompleted) started.complete();
                await Future<void>.delayed(const Duration(milliseconds: 60));
              }
              final kib = (old + fresh) * 4;
              return 'ended with no error: ${kib >= size ~/ 1024 ? 'the whole length' : 'SHORT, $kib of ${size ~/ 1024} KiB'}, ${fresh == 0
                  ? 'all old bytes'
                  : old == 0
                  ? 'all new bytes'
                  : 'old and new MIXED, byte values ${values.toList()..sort()}'}';
            } catch (e) {
              return 'error after ${old * 4} KiB: ${'$e'.split(':').first}';
            } finally {
              if (!started.isCompleted) started.complete();
            }
          }();
          await started.future;
          final bytes = Uint8List(replacement)..fillRange(0, replacement, 90);
          if (how == 'openWrite') {
            final sink = t.openWrite()..add(bytes);
            await sink.close();
          } else {
            await t.writeAsBytes(bytes);
          }
          final result = await read;
          outcomes[result] = (outcomes[result] ?? 0) + 1;
        }
        await dir.delete(recursive: true);
        print(
          'READ | replaced $label with $how | ${outcomes.entries.map((e) => '${e.value}x ${e.key}').join('; ')}',
        );
      });
    }
  }

  test('one piece, replaced while it is read', () async {
    final dir = fs.directory(
      '/rr_one_${DateTime.now().microsecondsSinceEpoch}',
    );
    await dir.create(recursive: true);
    const one = 16 * 1024 * 1024;
    final outcomes = <String, int>{};
    for (var round = 0; round < 40; round++) {
      final t = fs.file(fs.path.join(dir.path, 't'));
      await t.writeAsBytes(Uint8List(one)..fillRange(0, one, 67));
      final read = () async {
        try {
          final values = <int>{};
          var length = 0;
          await for (final chunk in t.openRead()) {
            length += chunk.length;
            for (var i = 0; i < chunk.length; i += 4096) {
              values.add(chunk[i]);
            }
          }
          return values.length == 1
              ? (values.first == 67
                        ? 'all old'
                        : values.first == 90
                        ? 'all new'
                        : 'all ${values.first}') +
                    (length == one ? '' : ', other length')
              : 'MIXED ${values.toList()..sort()}';
        } catch (e) {
          return 'error';
        }
      }();
      await Future<void>.delayed(Duration(milliseconds: round % 20));
      try {
        final sink = t.openWrite()
          ..add(Uint8List(1024)..fillRange(0, 1024, 90));
        await sink.close();
      } catch (_) {}
      final result = await read;
      outcomes[result] = (outcomes[result] ?? 0) + 1;
    }
    await dir.delete(recursive: true);
    print(
      'READ | a 16 MiB file (one piece) replaced at 40 different moments | ${outcomes.entries.map((e) => '${e.value}x ${e.key}').join('; ')}',
    );
  });
}
