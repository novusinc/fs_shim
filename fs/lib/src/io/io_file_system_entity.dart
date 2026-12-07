// ignore_for_file: public_member_api_docs
// The synchronous calls the lint prefers are faster, and block the calling isolate for
// as long as a loop of them lasts: on a device that is the UI thread.
// ignore_for_file: avoid_slow_async_io

library;

import 'dart:io' as io;

import 'package:fs_shim/fs_io.dart';
import 'package:fs_shim/fs_mixin.dart';
import 'package:fs_shim/src/io/io_file_system.dart';

import 'io_directory.dart';
import 'io_file_stat.dart';
import 'io_fs.dart';

/// FileSystemEntityIoImpl representation.
abstract class FileSystemEntityIoImpl
    with FileSystemEntityMixin
    implements FileSystemEntity {
  io.FileSystemEntity? ioFileSystemEntity;

  FileSystemEntity _me(_) => this;

  @override
  FileSystemIo get fs => fileSystemIo as FileSystemIo;

  @override
  String get path => ioFileSystemEntity!.path;

  @override
  String toString() => ioFileSystemEntity.toString();

  @override
  DirectoryIoImpl get parent => DirectoryIoImpl.io(ioFileSystemEntity!.parent);

  @override
  Future<bool> exists() => ioWrap(ioFileSystemEntity!.exists());

  @override
  Future<FileSystemEntity> delete({bool recursive = false}) //
  => ioWrap(ioFileSystemEntity!.delete(recursive: recursive)).then(_me);

  @override
  bool get isAbsolute => ioFileSystemEntity!.isAbsolute;

  @override
  Future<FileStat> stat() async =>
      FileStatImpl.io(await ioWrap(ioFileSystemEntity!.stat()));
}
