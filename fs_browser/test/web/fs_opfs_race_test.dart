/// What another call, or another tab, does between two steps of an operation comes out as
/// the file system's own exception; and a file's `Blob` is had without reading it.
@TestOn('browser')
library;

import 'dart:js_interop';
import 'dart:typed_data';

import 'package:fs_shim/fs_opfs_web.dart';
import 'package:test/test.dart';
import 'package:web/web.dart' as web;

/// Turns enough for each race to be lost at some step.
const _rounds = 20;

/// `EBUSY`, for which [FileSystemException] names no constant.
const _statusBusy = 16;

Matcher _failsWith(int status) =>
    isA<FileSystemException>().having((e) => e.status, 'status', status);

/// The error of [call], or null where it succeeded.
Future<Object?> _errorOf(Future<Object?> call) =>
    call.then<Object?>((_) => null, onError: (Object error) => error);

void main() {
  final fs = fileSystemOpfsWeb;
  final root = fs.directory('/opfs_race_test');
  final notFound = _failsWith(FileSystemException.statusNotFound);

  setUp(() => root.create(recursive: true));
  tearDown(() => root.delete(recursive: true));

  Future<File> newFile(String name) =>
      fs.file('${root.path}/$name').writeAsString(name);

  test('of two renames of a file, the second finds none', () async {
    for (var i = 0; i < _rounds; i++) {
      final file = await newFile('source$i');
      final errors = await Future.wait([
        _errorOf(file.rename('${root.path}/a$i')),
        _errorOf(file.rename('${root.path}/b$i')),
      ]);
      expect(errors.nonNulls.toList(), [notFound]);
    }
  });

  test('of two deletes of a file, the second finds none', () async {
    for (var i = 0; i < _rounds; i++) {
      final file = await newFile('file$i');
      final errors = await Future.wait([
        _errorOf(file.delete()),
        _errorOf(file.delete()),
      ]);
      expect(errors.nonNulls.toList(), [notFound]);
    }
  });

  // A browser refuses a second removal while the first runs.
  test('of two deletes of a directory, one finds it gone or busy', () async {
    for (var i = 0; i < _rounds; i++) {
      final directory = await fs.directory('${root.path}/dir$i').create();
      await newFile('dir$i/file');
      final errors = await Future.wait([
        _errorOf(directory.delete(recursive: true)),
        _errorOf(directory.delete(recursive: true)),
      ]);
      expect(errors.nonNulls.toList(), [
        anyOf(notFound, _failsWith(_statusBusy)),
      ]);
    }
  });

  test('a stat or a read beside a delete never throws another kind', () async {
    for (var i = 0; i < _rounds; i++) {
      final file = await newFile('read$i');
      final stat = file.stat();
      final read = _errorOf(file.readAsBytes());
      final deleted = file.delete();
      expect(
        (await stat).type,
        anyOf(FileSystemEntityType.file, FileSystemEntityType.notFound),
      );
      expect(await read, anyOf(isNull, isA<FileSystemException>()));
      await deleted;
    }
  });

  test('a file gives its Blob', () async {
    final bytes = Uint8List.fromList(List.generate(1000, (i) => i % 251));
    final file = await fs.file('${root.path}/blob').writeAsBytes(bytes);

    final blob = await fs.fileBlob(file.path) as web.Blob;

    expect(blob.size, bytes.length);
    expect((await blob.arrayBuffer().toDart).toDart.asUint8List(), bytes);
  });

  test('there is no Blob of a missing file or of a directory', () async {
    await expectLater(fs.fileBlob('${root.path}/missing'), throwsA(notFound));
    await expectLater(
      fs.fileBlob(root.path),
      throwsA(_failsWith(FileSystemException.statusIsADirectory)),
    );
  });
}
