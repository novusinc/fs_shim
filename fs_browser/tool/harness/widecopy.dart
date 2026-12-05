/// Whether wider copies into Dart memory keep every byte: 8 bytes per call (as 64-bit floats,
/// the only 8-byte path the SDK has), and 4 bytes per call with misaligned chunks, leftover
/// bytes and byte order handled; and what the 4-byte copy saves in a read's own pattern.
/// Compiled to WebAssembly.
library;

import 'dart:js_interop';
import 'dart:math';
import 'dart:typed_data';

import 'shim.dart';

@JS('Uint8Array')
extension type _NewBytes._(JSUint8Array _) implements JSUint8Array {
  external factory _NewBytes(int length);
}

@JS('Uint32Array')
extension type _NewWords._(JSUint32Array _) implements JSUint32Array {
  external factory _NewWords(JSArrayBuffer buffer, int byteOffset, int length);
}

@JS('Float64Array')
extension type _NewDoubles._(JSFloat64Array _) implements JSFloat64Array {
  external factory _NewDoubles(
    JSArrayBuffer buffer,
    int byteOffset,
    int length,
  );
}

extension on JSUint8Array {
  @JS('buffer')
  external JSArrayBuffer get buffer_;
  @JS('byteOffset')
  external int get byteOffset_;
  @JS('length')
  external int get length_;
  @JS('subarray')
  external JSUint8Array subarray_(int begin, int end);
  @JS('set')
  external void set_(JSUint8Array source, int offset);
}

/// Whether JavaScript lays a 32-bit number out with its low byte first.
final bool littleEndian = () {
  final bytes = _NewBytes(4);
  bytes.toDart[0] = 1; // a byte in JavaScript memory
  final word = _NewWords(bytes.buffer_, 0, 1).toDart[0];
  return word == 1;
}();

Uint32List _scratch = Uint32List(0);

/// Copies [chunk], from JavaScript memory, into [into] at [at]: 4 bytes per call where it can,
/// unpacked in Dart; the 1-byte copy where it cannot (another byte order).
void copyWide(Uint8List into, int at, JSUint8Array chunk) {
  final n = chunk.length_;
  if (!littleEndian || n < 16) {
    into.setRange(at, at + n, chunk.toDart);
    return;
  }
  var source = chunk;
  if (source.byteOffset_ % 4 != 0) {
    // A 32-bit view must start on a multiple of 4: an aligned copy, within JavaScript.
    source = _NewBytes(n)..set_(chunk, 0);
  }
  final count = n >> 2;
  if (_scratch.length < count) _scratch = Uint32List(count);
  _scratch.setRange(
    0,
    count,
    _NewWords(source.buffer_, source.byteOffset_, count).toDart,
  );
  for (var i = 0, o = at; i < count; i++, o += 4) {
    final w = _scratch[i];
    into[o] = w & 0xff;
    into[o + 1] = w >> 8 & 0xff;
    into[o + 2] = w >> 16 & 0xff;
    into[o + 3] = w >> 24;
  }
  // The 0 to 3 bytes left over.
  final tail = count << 2;
  if (tail < n) into.setRange(at + tail, at + n, source.toDart, tail);
}

void main() {
  test('widecopy', () async {
    final random = Random(20261205);
    // ignore: avoid_print
    print(
      'WIDE | byte order | ${littleEndian ? 'little-endian' : 'big-endian'}',
    );

    // 8 bytes per call: random bytes and NaN patterns, copied as 64-bit floats.
    {
      const count = 1 << 20; // 8 MiB
      final js = _NewBytes(count * 8);
      final bytes = js.toDart;
      for (var i = 0; i < bytes.length; i++) {
        bytes[i] = random.nextInt(256);
      }
      // Every eighth element a NaN with its own payload.
      for (var e = 0; e < count; e += 8) {
        bytes[e * 8 + 7] = 0x7f | (random.nextInt(2) << 7);
        bytes[e * 8 + 6] |= 0xf0;
      }
      final doubles = Float64List(count)
        ..setRange(0, count, _NewDoubles(js.buffer_, 0, count).toDart);
      final view = ByteData.sublistView(doubles);
      var wrong = 0, nans = 0;
      for (var e = 0; e < count; e++) {
        final b7 = bytes[e * 8 + 7], b6 = bytes[e * 8 + 6];
        if ((b7 & 0x7f) == 0x7f && (b6 & 0xf0) == 0xf0) nans++;
        for (var k = 0; k < 8; k++) {
          if (view.getUint8(e * 8 + k) != bytes[e * 8 + k]) {
            wrong++;
            break;
          }
        }
      }
      // ignore: avoid_print
      print(
        'WIDE | 8 bytes per call (64-bit floats) | $wrong of $count elements changed, $nans of them NaNs',
      );
    }

    // 4 bytes per call: random chunks at random offsets, against the 1-byte copy.
    {
      final pool = _NewBytes(4 << 20);
      final poolBytes = pool.toDart;
      for (var i = 0; i < poolBytes.length; i++) {
        poolBytes[i] = random.nextInt(256);
      }
      var cases = 0, wrong = 0, total = 0;
      for (var round = 0; round < 3000; round++) {
        final length = random.nextBool()
            ? random.nextInt(64)
            : random.nextInt(300 * 1024);
        final start = random.nextInt(poolBytes.length - length);
        final chunk = pool.subarray_(start, start + length);
        final at = random.nextInt(8);
        final wide = Uint8List(at + length + 8);
        final reference = Uint8List(at + length + 8);
        copyWide(wide, at, chunk);
        reference.setRange(at, at + length, chunk.toDart);
        var same = true;
        for (var i = 0; i < wide.length; i++) {
          if (wide[i] != reference[i]) {
            same = false;
            break;
          }
        }
        cases++;
        total += length;
        if (!same) wrong++;
      }
      // ignore: avoid_print
      print(
        'WIDE | 4 bytes per call, any offset and length | $wrong of $cases chunks differ (${total >> 20} MiB)',
      );
    }

    // Speed, in a read's own pattern: 64 KiB chunks into a 1 MiB piece, unaligned and aligned.
    {
      const size = 16 << 20;
      final source = _NewBytes(size + 1);
      final aligned = [
        for (var at = 0; at < size; at += 64 * 1024)
          source.subarray_(at, at + 64 * 1024),
      ];
      final unaligned = [
        for (var at = 1; at + 64 * 1024 <= size + 1; at += 64 * 1024)
          source.subarray_(at, at + 64 * 1024),
      ];
      final piece = Uint8List(1 << 20);
      void time(
        String name,
        void Function(JSUint8Array chunk, int at) copy,
        List<JSUint8Array> chunks,
      ) {
        final times = <int>[];
        for (var r = 0; r < 5; r++) {
          final watch = Stopwatch()..start();
          for (var i = 0; i < chunks.length; i++) {
            copy(chunks[i], (i % 16) * 64 * 1024);
          }
          times.add(watch.elapsedMicroseconds);
        }
        times.sort();
        // ignore: avoid_print
        print('BENCH | $name | ${(times[2] / 1000 / 16).toStringAsFixed(3)}');
      }

      time(
        '1 byte per call',
        (c, at) => piece.setRange(at, at + c.length_, c.toDart),
        aligned,
      );
      time(
        '4 bytes per call, aligned chunks',
        (c, at) => copyWide(piece, at, c),
        aligned,
      );
      time(
        '4 bytes per call, unaligned chunks',
        (c, at) => copyWide(piece, at, c),
        unaligned,
      );
    }
  }, timeout: const Timeout(Duration(minutes: 3)));
}
