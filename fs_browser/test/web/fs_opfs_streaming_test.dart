/// What the OPFS file system does with a file too large to hold: writes and
/// reads it in pieces, and replaces a file only once the new content is whole.
@TestOn('browser')
library;

import 'dart:async';
import 'dart:typed_data';

import 'package:fs_shim/fs_opfs_web.dart';
import 'package:test/test.dart';

const _mib = 1024 * 1024;

void main() {
  final fs = fileSystemOpfsWeb;
  late Directory dir;
  var count = 0;

  setUp(() async {
    dir = fs.directory(
      fs.path.join(
        fs.path.separator,
        'streaming_${DateTime.now().microsecondsSinceEpoch}_${count++}',
      ),
    );
    await dir.create(recursive: true);
  });
  tearDown(() async {
    await dir.delete(recursive: true);
  });

  File file(String name) => fs.file(fs.path.join(dir.path, name));

  Uint8List pattern(int length, [int seed = 0]) {
    final bytes = Uint8List(length);
    for (var i = 0; i < length; i++) {
      bytes[i] = (i * 31 + (i >> 12) + seed) & 0xff;
    }
    return bytes;
  }

  Uint8List joined(List<List<int>> chunks) {
    final builder = BytesBuilder(copy: false);
    chunks.forEach(builder.add);
    return builder.takeBytes();
  }

  test('a streamed write replaces the file only when it is closed', () async {
    final target = file('a');
    await target.writeAsString('old');

    final sink = target.openWrite();
    sink.add('new'.codeUnits);
    await sink.flush();
    expect(await target.readAsString(), 'old');

    await sink.close();
    expect(await target.readAsString(), 'new');
  });

  test('a buffer added may be reused at once', () async {
    final target = file('a');
    final buffer = Uint8List.fromList([1, 2, 3]);

    final sink = target.openWrite();
    sink.add(buffer);
    buffer.fillRange(0, 3, 9);
    sink.add(buffer);
    await sink.close();

    expect(await target.readAsBytes(), [1, 2, 3, 9, 9, 9]);
  });

  test('a write given up leaves the file as it was, and makes none', () async {
    final existing = file('existing');
    await existing.writeAsString('old');
    final created = file('created');

    for (final target in [existing, created]) {
      final sink = target.openWrite();
      sink.add([1, 2, 3]);
      sink.addError(StateError('stop'));
      await expectLater(sink.close(), throwsStateError);
    }

    expect(await existing.readAsString(), 'old');
    expect(await created.exists(), isFalse);
  });

  test('a source that fails fails addStream', () async {
    final sink = file('a').openWrite();

    await expectLater(
      sink.addStream(Stream<List<int>>.error(StateError('source'))),
      throwsStateError,
    );
    await sink.close();
  });

  test('a write into a directory that is not there fails', () async {
    final sink = fs.file(fs.path.join(dir.path, 'no', 'a')).openWrite();
    sink.add([1]);

    await expectLater(sink.close(), throwsA(isA<FileSystemException>()));
    await expectLater(sink.done, throwsA(isA<FileSystemException>()));
  });

  test('a large stream is held back while it is written', () async {
    const chunkSize = 256 * 1024;
    const chunks = 40;
    var pauses = 0;
    final source = StreamController<List<int>>(onPause: () => pauses++);
    for (var i = 0; i < chunks; i++) {
      source.add(pattern(chunkSize, i));
    }
    unawaited(source.close());

    final target = file('large');
    final sink = target.openWrite();
    await sink.addStream(source.stream);
    await sink.close();

    expect(pauses, greaterThan(0));
    final written = await target.readAsBytes();
    expect(written.length, chunks * chunkSize);
    for (var i = 0; i < chunks; i++) {
      expect(
        Uint8List.sublistView(written, i * chunkSize, (i + 1) * chunkSize),
        pattern(chunkSize, i),
        reason: 'chunk $i',
      );
    }
  });

  test('a file is read in pieces, whole or a range of it', () async {
    final bytes = pattern(8 * _mib);
    final target = file('large');
    await target.writeAsBytes(bytes);

    final whole = await target.openRead().toList();
    expect(whole.length, greaterThan(1));
    expect(joined(whole), bytes);

    const start = 5 * _mib + 7;
    expect(
      joined(await target.openRead(start, start + 100).toList()),
      bytes.sublist(start, start + 100),
    );
    expect(await target.openRead(start, start).toList(), isEmpty);
  });

  test('a reader that stops early can be followed by a write', () async {
    final target = file('large');
    await target.writeAsBytes(pattern(4 * _mib));

    await target.openRead().first;
    await target.writeAsString('after');

    expect(await target.readAsString(), 'after');
  });

  test('append, through a sink and in one call, keeps what is there', () async {
    final target = file('a');
    await target.writeAsBytes(pattern(2 * _mib));

    final sink = target.openWrite(mode: FileMode.append);
    sink.add([1, 2]);
    await sink.close();
    await target.writeAsBytes(Uint8List.fromList([3]), mode: FileMode.append);

    final written = await target.readAsBytes();
    expect(written.length, 2 * _mib + 3);
    expect(written.sublist(0, 2 * _mib), pattern(2 * _mib));
    expect(written.sublist(2 * _mib), [1, 2, 3]);
  });

  test('a large file is copied, and renamed over another', () async {
    final bytes = pattern(4 * _mib);
    final source = file('source');
    await source.writeAsBytes(bytes);
    final other = file('other');
    await other.writeAsString('in the way');

    final copy = await source.copy(file('copy').path);
    expect(await copy.readAsBytes(), bytes);

    await source.rename(other.path);
    expect(await source.exists(), isFalse);
    expect(await other.readAsBytes(), bytes);
  });
}
