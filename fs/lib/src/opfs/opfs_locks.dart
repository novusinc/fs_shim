// ignore_for_file: public_member_api_docs

/// One holder of a file at a time, across the page, its workers and tabs, with the browser's
/// Web Locks: the browser refuses a move or removal of a file another one holds instead of
/// waiting. Safari 15.2 and 15.3 have none: there the call runs as it is.
library;

import 'dart:async';
import 'dart:js_interop';

@JS('navigator.locks')
external _LockManager? get _locks;

extension type _LockManager._(JSObject _) implements JSObject {
  external JSPromise<JSAny?> request(String name, JSFunction held);
}

/// Runs [body] while holding [name]. Not re-entrant.
Future<T> opfsLocked<T>(String name, Future<T> Function() body) async {
  final locks = _locks;
  if (locks == null) return body();
  late T result;
  (Object, StackTrace)? failure;
  Future<JSAny?> run() async {
    try {
      result = await body();
    } catch (e, s) {
      failure = (e, s);
    }
    return null;
  }

  await locks.request(name, ((JSAny? _) => run().toJS).toJS).toDart;
  if (failure case (final error, final stackTrace)) {
    Error.throwWithStackTrace(error, stackTrace);
  }
  return result;
}

/// Holds two names, taken in one order whoever asks, so two calls cannot wait for each other.
Future<T> opfsLockedPair<T>(String a, String b, Future<T> Function() body) {
  if (a == b) return opfsLocked(a, body);
  final (first, second) = a.compareTo(b) < 0 ? (a, b) : (b, a);
  return opfsLocked(first, () => opfsLocked(second, body));
}
