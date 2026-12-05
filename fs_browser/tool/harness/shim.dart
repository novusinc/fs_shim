// Just enough of package:test for the harness files to run as an ordinary page, reporting
// each printed line to the server that serves it.
library;

import 'dart:async';
import 'dart:js_interop';

import 'package:web/web.dart' as web;

final _tests = <(String, Future<void> Function())>[];

class TestOn {
  const TestOn(String platform);
}

class Timeout {
  const Timeout(Duration duration);
}

void test(String name, dynamic Function() body, {Timeout? timeout}) =>
    _tests.add((name, () async => await body()));

void expect(Object? actual, Object? expected) {
  if (actual != expected) throw StateError('expected $expected, got $actual');
}

Future<void> report(String line) async {
  await web.window
      .fetch('/line?${Uri(queryParameters: {'x': line}).query}'.toJS)
      .toDart;
}

Future<void> runAll() async {
  var sent = Future<void>.value();
  void send(String line) => sent = sent.then((_) => report(line));
  await runZoned(
    () async {
      send('AGENT | ${web.window.navigator.userAgent}');
      for (final (name, body) in _tests) {
        try {
          await body().timeout(const Duration(minutes: 4));
        } catch (e) {
          send('ERROR | $name | ${'$e'.replaceAll('\n', ' ')}');
        }
        web.document.body!.textContent = 'ran: $name';
      }
    },
    zoneSpecification: ZoneSpecification(print: (_, _, _, line) => send(line)),
  );
  send('DONE');
  await sent;
  web.document.body!.textContent = 'Finished. This tab can be closed.';
}
