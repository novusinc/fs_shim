/// Two page contexts (frames of one origin, as two tabs would be) writing one file at once.
library;

import 'dart:async';
import 'dart:js_interop';
import 'dart:typed_data';

import 'package:fs_shim/fs_opfs_web.dart';
import 'package:web/web.dart' as web;

Future<void> _send(String line) async {
  await web.window
      .fetch('/line?${Uri(queryParameters: {'x': line}).query}'.toJS)
      .toDart;
}

Future<void> _child(String who) async {
  final fs = fileSystemOpfsWeb;
  final t = fs.file('/two_tabs/t');
  final value = who == 'a' ? 65 : 66;
  var failed = 0, total = 0;
  String? first;
  for (var round = 0; round < 60; round++) {
    await Future.wait([
      for (var i = 0; i < 4; i++)
        () async {
          total++;
          try {
            if (i.isEven) {
              final s = t.openWrite()
                ..add(Uint8List(2048)..fillRange(0, 2048, value));
              await s.close();
            } else {
              await t.writeAsBytes(Uint8List(2048)..fillRange(0, 2048, value));
            }
          } catch (e) {
            failed++;
            first ??= '$e'.replaceAll('\n', ' ');
          }
        }(),
    ]);
  }
  web.window.parent!.postMessage(
    '$failed|$total|${first ?? ''}'.toJS,
    web.window.location.origin.toJS,
  );
}

Future<void> main() async {
  final who = Uri.base.queryParameters['tab'];
  if (who != null) return _child(who);
  await _send('AGENT | ${web.window.navigator.userAgent}');
  final fs = fileSystemOpfsWeb;
  await fs.directory('/two_tabs').create(recursive: true);
  await fs
      .file('/two_tabs/t')
      .writeAsBytes(Uint8List(2048)..fillRange(0, 2048, 48));
  final results = <String>[];
  final done = Completer<void>();
  web.window.onmessage = ((web.MessageEvent e) {
    results.add((e.data! as JSString).toDart);
    if (results.length == 2) done.complete();
  }).toJS;
  for (final tab in ['a', 'b']) {
    web.document.body!.appendChild(
      web.HTMLIFrameElement()..src = 'index.html?tab=$tab',
    );
  }
  await done.future.timeout(const Duration(minutes: 3), onTimeout: () {});
  var failed = 0, total = 0;
  var first = '';
  for (final r in results) {
    final parts = r.split('|');
    failed += int.parse(parts[0]);
    total += int.parse(parts[1]);
    if (first.isEmpty) first = parts[2];
  }
  final mixed =
      (await fs.file('/two_tabs/t').readAsBytes()).toSet().length != 1;
  await fs.directory('/two_tabs').delete(recursive: true);
  final why = first.isEmpty
      ? ''
      : ' | ${first.substring(0, first.length < 100 ? first.length : 100)}';
  await _send(
    'HARD | two page contexts writing one file | $failed of $total calls failed (${results.length} of 2 reported); ${mixed ? 'WRONG mixed content' : 'results right'}$why',
  );
  await _send('DONE');
}
