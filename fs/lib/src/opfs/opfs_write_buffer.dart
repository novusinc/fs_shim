// ignore_for_file: public_member_api_docs

/// Buffers that a write in pieces fills and hands to the writer worker, which hands them
/// back: a long write then leaves little for the browser to collect.
library;

import 'dart:js_interop';
import 'dart:math';
import 'dart:typed_data';

import 'package:meta/meta.dart';

@JS('ArrayBuffer')
extension type _ArrayBuffer._(JSArrayBuffer _) implements JSArrayBuffer {
  external factory _ArrayBuffer(int length);
}

@JS('Uint8Array')
extension type _View._(JSObject _) implements JSObject {
  external factory _View(JSArrayBuffer buffer);
  external void set(JSUint8Array source, int offset);
}

/// A JavaScript buffer of [size] bytes being filled, [length] of them so far.
class OpfsWriteBuffer {
  OpfsWriteBuffer._(this.data) : _view = _View(data);

  static const size = 1024 * 1024;

  /// How many buffers are kept for the next writes, for as long as the page lives.
  static const kept = 8;

  static final _free = <JSArrayBuffer>[];

  /// How many times a buffer was taken, and how many were made for it.
  @visibleForTesting
  static var taken = 0;

  @visibleForTesting
  static var made = 0;

  /// An empty buffer: one kept where there is one.
  static OpfsWriteBuffer take() {
    taken++;
    if (_free.isNotEmpty) return OpfsWriteBuffer._(_free.removeLast());
    made++;
    return OpfsWriteBuffer._(_ArrayBuffer(size));
  }

  /// Keeps [data], handed back by the worker or never handed over, for a later write.
  static void give(JSArrayBuffer data) {
    if (_free.length < kept) _free.add(data);
  }

  /// The buffer itself, gone from the page while the worker has it.
  final JSArrayBuffer data;
  final _View _view;
  var length = 0;

  bool get isFull => length == size;

  /// Copies what there is room for of [bytes] from [start]; returns how many.
  int fill(Uint8List bytes, int start) {
    final count = min(size - length, bytes.length - start);
    // Copied by JavaScript: element by element from Dart is far slower as WebAssembly.
    _view.set(Uint8List.sublistView(bytes, start, start + count).toJS, length);
    length += count;
    return count;
  }
}
