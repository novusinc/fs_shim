import 'dart:async';

/// File streaming sink.
abstract class FileStreamSink implements StreamSink<List<int>> {
  /// Returns a [Future] that completes once all buffered data is accepted by the
  /// underlying [StreamConsumer].
  ///
  /// This method must not be called while an [addStream] is incomplete.
  ///
  /// NOTE: This is not necessarily the same as the data being flushed by the
  /// operating system.
  Future<void> flush();
}

/// A [FileStreamSink] that can also put bytes at a position of the file, not only after the last.
///
/// **What `add` and `writeAt` do together:** `add` writes after the furthest byte written so far,
/// wherever `writeAt` has been; `writeAt` replaces what is at [position] and may extend the file. The
/// file is as long as its furthest byte, and a byte nothing was written at reads as zero. As with any
/// sink, nothing is visible at the file's path until [close] returns, and then all of it is.
///
/// For a writer that does not know a part of what it writes until the end (an MP4 whose index goes
/// before the data, and is written last into the space left for it).
abstract class PositionalFileStreamSink implements FileStreamSink {
  /// Writes [data] at [position] bytes from the start of the file, and completes when it is
  /// accepted: a caller that waits for each write keeps no more than one in memory.
  ///
  /// One call at a time: wait for the one before. Throws a [StateError] once the sink is closed, and
  /// an [UnsupportedError] where the file system cannot write at a position (before anything is written).
  Future<void> writeAt(int position, List<int> data);
}
