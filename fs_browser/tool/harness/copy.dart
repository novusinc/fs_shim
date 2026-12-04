/// Ways to get a Dart list's bytes into a JavaScript buffer that is used again.
library;

import 'dart:js_interop';
import 'dart:js_interop_unsafe';
import 'dart:typed_data';

import 'shim.dart';

const mib = 1024 * 1024;

@JS('ArrayBuffer')
extension type _Buffer._(JSObject _) implements JSObject {
  external factory _Buffer(int length);
}

@JS('Uint8Array')
extension type _View._(JSObject _) implements JSObject {
  external factory _View(JSObject buffer);
  external void set(JSUint8Array source, int offset);
}

void main() {
  test('copy', () async {
    final data = Uint8List(8 * mib);
    for (var i = 0; i < data.length; i += 4096) {
      data[i] = i >> 12 & 0xff;
    }
    final buffer = _Buffer(mib);
    final view = _View(buffer);
    final wrapped = (buffer as JSArrayBuffer).toDart.asUint8List();
    var check = 0;
    void measure(String name, int total, void Function() body) {
      final times = <int>[];
      for (var round = 0; round < 3; round++) {
        final watch = Stopwatch()..start();
        body();
        times.add(watch.elapsedMicroseconds);
        check += wrapped[mib - 4096];
      }
      times.sort();
      // ignore: avoid_print
      print('COPY | $name | ${(times[1] / 1000 / total).toStringAsFixed(2)} ms per MiB');
    }

    measure('today: copy the chunk, hand it to JavaScript (64 KiB chunks)', 8, () {
      for (var at = 0; at < data.length; at += 64 * 1024) {
        check += Uint8List.fromList(Uint8List.sublistView(data, at, at + 64 * 1024)).toJS.hashCode & 1;
      }
    });
    measure('reused buffer, setRange with a skip (as benchmarked), 2 MiB add', 2, () {
      for (var at = 0; at < 2 * mib; at += mib) {
        wrapped.setRange(0, mib, data, at);
      }
    });
    measure('reused buffer, setRange of a view (64 KiB chunks)', 8, () {
      for (var at = 0; at < data.length; at += 64 * 1024) {
        wrapped.setRange(at % mib, at % mib + 64 * 1024, Uint8List.sublistView(data, at, at + 64 * 1024));
      }
    });
    measure('reused buffer, JavaScript set of the chunk (64 KiB chunks)', 8, () {
      for (var at = 0; at < data.length; at += 64 * 1024) {
        view.set(Uint8List.sublistView(data, at, at + 64 * 1024).toJS, at % mib);
      }
    });
    // ignore: avoid_print
    print('COPY | check | ${check >= 0}');
  });
}
