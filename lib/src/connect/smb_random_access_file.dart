import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:smb_connect/smb_connect.dart';
import 'package:smb_connect/src/connect/smb_tree.dart';
import 'package:smb_connect/src/smb_constants.dart';

abstract class SmbRandomAccessFileController {
  final SmbFile file;
  final SmbTree tree;
  final FileMode mode;

  SmbRandomAccessFileController(this.file, this.tree, this.mode);

  int modeToAccess() {
    switch (mode) {
      case FileMode.read:
        return SmbConstants.O_RDONLY;
      case FileMode.append:
      case FileMode.write:
        return SmbConstants.O_RDONLY | SmbConstants.FILE_WRITE_DATA;
      case FileMode.writeOnly:
      case FileMode.writeOnlyAppend:
        return SmbConstants.FILE_WRITE_DATA;
    }
    return 0;
  }

  Future<int?> open();
  Future close();

  Future<int> read(Uint8List buff, int offset, int length);
  Future<int> write(List<int> buff, int position, int offset, int length);
}

class SmbRandomAccessFile implements RandomAccessFile {
  final SmbRandomAccessFileController controller;
  final SmbFile file;
  bool _inited = false;
  bool _closed = false;
  Future<void>? _opening;
  final SmbReadRamp? _readRamp;
  bool _hasRead = false;
  int _fileSize;

  int _position;

  SmbRandomAccessFile(this.file, this.controller,
      [this._position = 0, this._readRamp])
      : _fileSize = file.size,
        _buffer = Uint8List(controller.tree.config.readBufferSize);

  Future<void> _init() {
    _checkOpen();
    return _opening ??= () async {
      final size = await controller.open();
      if (size == null) throw FileSystemException('Cannot open SMB file', path);
      _fileSize = size;
      _inited = true;
    }();
  }

  void _checkOpen() {
    if (_closed) throw FileSystemException('SMB file is closed', path);
  }

  @override
  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    try {
      await _opening;
    } finally {
      if (_inited) await controller.close();
      _clearReadBuffer();
    }
  }

  @override
  void closeSync() {
    throw UnimplementedError("Sync methods not supported");
  }

  @override
  Future<RandomAccessFile> flush() async {
    return this;
  }

  @override
  void flushSync() {}

  @override
  Future<int> length() async => _fileSize;

  @override
  int lengthSync() => _fileSize;

  @override
  String get path => file.path;

  @override
  Future<int> position() async {
    return _position;
  }

  @override
  int positionSync() => _position;

  int _bufferFilePosition = 0;
  int _bufferReadPosition = 0;
  int _bufferLength = 0;
  final Uint8List _buffer;

  void _clearReadBuffer() {
    _bufferReadPosition = 0;
    _bufferLength = 0;
  }

  Future<int> _readToBuff(int offset) async {
    await _init();
    int remainSize = _fileSize - offset;
    _checkOpen();
    int length = min(
        remainSize, min(_buffer.length, _readRamp?.readSize ?? _buffer.length));
    if (length <= 0) return 0;
    int res = await controller.read(_buffer, offset, length);
    _checkOpen();
    if (res < 0) res = 0;
    if (res > length) {
      throw FileSystemException('Invalid SMB read length', path);
    }
    _bufferFilePosition = offset;
    _bufferReadPosition = 0;
    _bufferLength = res;
    return res;
  }

  int readFromBuffer(List<int> dst, int start, int length) {
    final count = min(length, _bufferLength - _bufferReadPosition);
    dst.setRange(start, start + count, _buffer, _bufferReadPosition);
    _bufferReadPosition += count;
    return count;
  }

  bool _positionInBuffer(int offset) {
    return _bufferFilePosition + _bufferReadPosition <= offset &&
        offset < _bufferFilePosition + _bufferLength;
  }

  @override
  Future<Uint8List> read(int count) async {
    RangeError.checkNotNegative(count, 'count');
    Uint8List buff = Uint8List(count);
    final length = await readInto(buff);
    return Uint8List.sublistView(buff, 0, length);
  }

  @override
  Uint8List readSync(int count) {
    Uint8List buff = Uint8List(count);
    readIntoSync(buff);
    return buff;
  }

  final Uint8List _byteBuff = Uint8List(1);

  @override
  Future<int> readByte() async {
    return await readInto(_byteBuff) == 0 ? -1 : _byteBuff[0];
  }

  @override
  int readByteSync() {
    readIntoSync(_byteBuff);
    return _byteBuff[0];
  }

  @override
  Future<int> readInto(List<int> buff, [int start = 0, int? end]) async {
    end ??= buff.length;
    RangeError.checkValidRange(start, end, buff.length);
    await _init();
    int length = end - start;
    int res = 0;

    while (length > 0 && _position < _fileSize) {
      _checkOpen();
      if (!_positionInBuffer(_position)) {
        if (await _readToBuff(_position) == 0) break;
      }
      var n = readFromBuffer(buff, start, length);
      length -= n;
      start += n;
      res += n;
      _position += n;
      if (n > 0) {
        _hasRead = true;
        _readRamp?.recordRead(n);
      }
    }
    return res;
  }

  @override
  int readIntoSync(List<int> buffer, [int start = 0, int? end]) {
    throw UnimplementedError("Sync methods not supported");
  }

  @override
  Future<RandomAccessFile> setPosition(int position) async {
    _checkOpen();
    RangeError.checkNotNegative(position, 'position');
    final moved = position != _position;
    _position = position;
    if (position >= _bufferFilePosition &&
        position < _bufferFilePosition + _bufferLength) {
      _bufferReadPosition = position - _bufferFilePosition;
    } else {
      _clearReadBuffer();
      if (moved && _hasRead) _readRamp?.reset();
    }
    return this;
  }

  @override
  void setPositionSync(int position) {
    _position = position;
  }

  @override
  Future<RandomAccessFile> truncate(int length) {
    throw UnimplementedError("Truncate methods not supported");
  }

  @override
  void truncateSync(int length) {
    throw UnimplementedError("Truncate methods not supported");
  }

  @override
  Future<RandomAccessFile> lock(
      [FileLock mode = FileLock.exclusive, int start = 0, int end = -1]) {
    throw UnimplementedError("Lock/Unlock methods not supported");
  }

  @override
  void lockSync(
      [FileLock mode = FileLock.exclusive, int start = 0, int end = -1]) {
    throw UnimplementedError("Lock/Unlock methods not supported");
  }

  @override
  Future<RandomAccessFile> unlock([int start = 0, int end = -1]) {
    throw UnimplementedError("Lock/Unlock methods not supported");
  }

  @override
  void unlockSync([int start = 0, int end = -1]) {
    throw UnimplementedError("Lock/Unlock methods not supported");
  }

  @override
  Future<RandomAccessFile> writeByte(int value) async {
    _byteBuff[0] = value;
    await writeFrom(_byteBuff);
    return this;
  }

  @override
  int writeByteSync(int value) {
    _byteBuff[0] = value;
    writeFromSync(_byteBuff);
    return 1;
  }

  @override
  Future<RandomAccessFile> writeFrom(List<int> buffer,
      [int start = 0, int? end]) async {
    await _init(); //await initWrite();
    end ??= buffer.length;
    int length = end - start;
    await controller.write(buffer, _position, start, length);
    _fileSize += length;
    _clearReadBuffer();
    return this;
  }

  @override
  void writeFromSync(List<int> buffer, [int start = 0, int? end]) {
    throw UnimplementedError("Sync methods not supported");
  }

  @override
  Future<RandomAccessFile> writeString(String string,
      {Encoding encoding = utf8}) async {
    await writeFrom(encoding.encode(string));
    return this;
  }

  @override
  void writeStringSync(String string, {Encoding encoding = utf8}) {
    writeFromSync(encoding.encode(string));
  }
}
