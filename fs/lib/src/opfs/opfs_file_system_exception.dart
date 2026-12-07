// ignore_for_file: public_member_api_docs

import 'package:fs_shim/fs.dart' as fs;

OpfsError get _noSuchPathError => OpfsError(2, 'No such file or directory');

OpfsError get _notEmptyError => OpfsError(39, 'Directory not empty');

OpfsError get _alreadyExistsError => OpfsError(17, 'File exists');

OpfsError get _notADirectoryError => OpfsError(20, 'Not a directory');

OpfsError get _isADirectoryError => OpfsError(21, 'Is a directory');

OpfsError get _invalidArgumentError => OpfsError(22, 'Invalid argument');

OpfsError get _noSpaceError => OpfsError(28, 'No space left on device');

OpfsError get _busyError => OpfsError(16, 'Device or resource busy');

OpfsError get _ioError => OpfsError(5, 'Input/output error');

/// OpfsError representation.
class OpfsError implements fs.OSError {
  OpfsError(this.errorCode, this.message);

  @override
  final int errorCode;
  @override
  final String message;

  @override
  String toString() {
    return '(OS Error: $message, errno = $errorCode)';
  }
}

OpfsFileSystemException opfsNotADirectoryException(String path, String msg) =>
    OpfsFileSystemException(
      fs.FileSystemException.statusNotADirectory,
      path,
      msg,
      _notADirectoryError,
    );

OpfsFileSystemException opfsIsADirectoryException(String path, String msg) =>
    OpfsFileSystemException(
      fs.FileSystemException.statusIsADirectory,
      path,
      msg,
      _isADirectoryError,
    );

OpfsFileSystemException opfsInvalidArgumentException(String path, String msg) =>
    OpfsFileSystemException(
      fs.FileSystemException.statusInvalidArgument,
      path,
      msg,
      _invalidArgumentError,
    );

/// The browser's quota, or the disk, is full.
OpfsFileSystemException opfsNoSpaceException(String path, String msg) =>
    OpfsFileSystemException(28, path, msg, _noSpaceError);

/// Something else holds the file.
OpfsFileSystemException opfsBusyException(String path, String msg) =>
    OpfsFileSystemException(16, path, msg, _busyError);

/// A read or write failed for a reason of the browser's.
OpfsFileSystemException opfsIoException(String path, String msg) =>
    OpfsFileSystemException(5, path, msg, _ioError);

OpfsFileSystemException opfsNotEmptyException(String path, String msg) =>
    OpfsFileSystemException(
      fs.FileSystemException.statusNotEmpty,
      path,
      msg,
      _notEmptyError,
    );

OpfsFileSystemException opfsNotFoundException(String path, String msg) =>
    OpfsFileSystemException(
      fs.FileSystemException.statusNotFound,
      path,
      msg,
      _noSuchPathError,
    );

OpfsFileSystemException opfsAlreadyExistsException(String path, String msg) =>
    OpfsFileSystemException(
      fs.FileSystemException.statusAlreadyExists,
      path,
      msg,
      _alreadyExistsError,
    );

/// The browser's error [name] (a `DOMException`'s), thrown during [operation] on [path],
/// as the file system's exception.
OpfsFileSystemException opfsNamedException(
  String name,
  String message,
  String path,
  String operation,
) => switch (name) {
  'NotFoundError' => opfsNotFoundException(path, operation),
  // What removing a directory that is not empty says.
  'InvalidModificationError' => opfsNotEmptyException(path, operation),
  'QuotaExceededError' => opfsNoSpaceException(path, operation),
  'NoModificationAllowedError' => opfsBusyException(
    path,
    '$operation: $message',
  ),
  _ => opfsIoException(path, '$operation: $name: $message'),
};

/// OpfsFileSystemException representation.
class OpfsFileSystemException implements fs.FileSystemException {
  OpfsFileSystemException(
    this.status,
    this.path, [
    this._message,
    this.osError,
  ]);

  @override
  final int status;

  final String? _message;
  @override
  final OpfsError? osError;

  @override
  String get message => (_message ?? osError?.message)!;

  @override
  final String path;

  @override
  String toString() {
    return "[$status] FileSystemException: $message, path = '$path' $osError";
  }
}
