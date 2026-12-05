/// What it costs, per MiB, to move bytes between JavaScript and Dart memory and to read them,
/// each way on its own. Meant to be compiled to WebAssembly (as JavaScript nothing crosses).
library;

import 'dart:js_interop';
import 'dart:typed_data';

import 'shim.dart';

const mib = 1024 * 1024;
const size = 16 * mib;

@JS('Uint8Array')
extension type _Bytes._(JSObject _) implements JSObject {
  external factory _Bytes(int length);
  external void set(JSUint8Array source, int offset);
  external JSUint32Array get words;
}

extension on JSUint8Array {
  @JS('buffer')
  external JSArrayBuffer get _buffer;

  @JS('subarray')
  external JSUint8Array _subarray(int begin, int end);
}

@JS('Uint32Array')
extension type _Words._(JSObject _) implements JSObject {
  external factory _Words(JSArrayBuffer buffer);
}

int sumBytes(Uint8List bytes) {
  var sum = 0;
  for (var i = 0; i < bytes.length; i++) {
    sum += bytes[i];
  }
  return sum;
}

/// The bytes of [words] in a byte list of Dart's (little-endian, as every browser lays out a
/// JavaScript Uint32Array).
Uint8List unpack(Uint32List words) {
  final out = Uint8List(words.length * 4);
  for (var i = 0, o = 0; i < words.length; i++, o += 4) {
    final w = words[i];
    out[o] = w & 0xff;
    out[o + 1] = w >> 8 & 0xff;
    out[o + 2] = w >> 16 & 0xff;
    out[o + 3] = w >> 24;
  }
  return out;
}

int sumWords(Uint32List words) {
  var sum = 0;
  for (var i = 0; i < words.length; i++) {
    final w = words[i];
    sum += (w & 0xff) + (w >> 8 & 0xff) + (w >> 16 & 0xff) + (w >> 24);
  }
  return sum;
}

void main() {
  test('crossing', () async {
    // The same bytes in JavaScript memory and in Dart memory.
    final native = Uint8List(size);
    for (var i = 0; i < size; i++) {
      native[i] = i * 7 & 0xff;
    }
    final expected = sumBytes(native);
    final jsArray = native.toJS; // a copy in JavaScript memory
    final jsBacked = jsArray.toDart; // a view of it, in Dart
    final jsWords = (_Words(jsArray._buffer) as JSUint32Array).toDart;
    var check = 0;

    void row(String name, int Function() body) {
      final times = <int>[];
      for (var r = 0; r < 5; r++) {
        final watch = Stopwatch()..start();
        check ^= body();
        times.add(watch.elapsedMicroseconds);
      }
      times.sort();
      // ignore: avoid_print
      print(
        'BENCH | $name | ${(times[2] / 1000 / (size / mib)).toStringAsFixed(3)}',
      );
    }

    row('copy JavaScript to Dart, 1 byte per call (setRange)', () {
      final into = Uint8List(size)..setRange(0, size, jsBacked);
      return into[size - 1];
    });
    row('copy JavaScript to Dart, 4 bytes per call (Uint32List.setRange)', () {
      final into = Uint32List(size ~/ 4)..setRange(0, size ~/ 4, jsWords);
      return into[size ~/ 4 - 1];
    });
    row('copy Dart to JavaScript (toJS)', () => native.toJS.toDart[size - 1]);
    row('copy within JavaScript (set)', () {
      final into = _Bytes(size)..set(jsArray, 0);
      return (into as JSUint8Array).toDart[size - 1];
    });
    row('read each byte, in Dart memory', () {
      final sum = sumBytes(native);
      if (sum != expected) throw StateError('sum');
      return sum;
    });
    row('read each byte, in JavaScript memory', () {
      final sum = sumBytes(jsBacked);
      if (sum != expected) throw StateError('sum');
      return sum;
    });
    row('read 4 bytes per call, in JavaScript memory (Uint32List view)', () {
      final sum = sumWords(jsWords);
      if (sum != expected) throw StateError('sum');
      return sum;
    });
    row('copy to Dart 4 bytes per call, then read each byte there', () {
      final words = Uint32List(size ~/ 4)..setRange(0, size ~/ 4, jsWords);
      final sum = sumWords(words);
      if (sum != expected) throw StateError('sum');
      return sum;
    });
    // As a read gathers: chunks of 64 KiB into a piece of 1 MiB.
    final chunks = [
      for (var at = 0; at < size; at += 64 * 1024)
        jsArray._subarray(at, at + 64 * 1024).toDart,
    ];
    final piece = Uint8List(mib);
    row(
      'copy JavaScript to Dart, 1 byte per call, 64 KiB chunks into a 1 MiB piece',
      () {
        for (var i = 0; i < chunks.length; i++) {
          piece.setRange(
            (i % 16) * 64 * 1024,
            (i % 16 + 1) * 64 * 1024,
            chunks[i],
          );
        }
        return piece[mib - 1];
      },
    );
    row(
      'copy JavaScript to Dart, 1 byte per call, 64 KiB chunks into new 1 MiB pieces',
      () {
        var into = Uint8List(mib);
        for (var i = 0; i < chunks.length; i++) {
          if (i % 16 == 0) into = Uint8List(mib);
          into.setRange(
            (i % 16) * 64 * 1024,
            (i % 16 + 1) * 64 * 1024,
            chunks[i],
          );
        }
        return into[mib - 1];
      },
    );
    row('copy to Dart 4 bytes per call, then unpack into a byte list', () {
      final words = Uint32List(size ~/ 4)..setRange(0, size ~/ 4, jsWords);
      final bytes = unpack(words);
      if (bytes[size - 1] != native[size - 1]) throw StateError('unpacked');
      return bytes[size - 1];
    });
    row('copy to Dart 4 bytes per call, unpack, then read each byte there', () {
      final words = Uint32List(size ~/ 4)..setRange(0, size ~/ 4, jsWords);
      final sum = sumBytes(unpack(words));
      if (sum != expected) throw StateError('sum');
      return sum;
    });
    row(
      'copy to Dart 4 bytes per call, then read each byte of a byte view',
      () {
        final words = Uint32List(size ~/ 4)..setRange(0, size ~/ 4, jsWords);
        final sum = sumBytes(words.buffer.asUint8List());
        if (sum != expected) throw StateError('sum');
        return sum;
      },
    );
    row('copy to Dart 1 byte per call, then read each byte there', () {
      final bytes = Uint8List(size)..setRange(0, size, jsBacked);
      final sum = sumBytes(bytes);
      if (sum != expected) throw StateError('sum');
      return sum;
    });
    // ignore: avoid_print
    print('BENCH | check | ${check & 1}');
  }, timeout: const Timeout(Duration(minutes: 3)));
}
