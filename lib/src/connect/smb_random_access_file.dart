import 'dart:async';
import 'dart:collection';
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

  /// Whether several [read] calls may be in flight at once (SMB2).
  bool get supportsConcurrentReads => false;

  /// Largest single [read] the connection accepts.
  int get maxReadSize => tree.config.readBufferSize;
}

/// A READ issued ahead of the reader; [result] is the byte count.
class _ReadAhead {
  final int offset, length;
  final Uint8List buffer;
  final Future<int> result;
  bool arrived = false;
  _ReadAhead(this.offset, this.length, this.buffer, this.result);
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

  final Queue<_ReadAhead> _ahead = ListQueue();

  int get _depth =>
      controller.supportsConcurrentReads ? (_readRamp?.pipelineDepth ?? 0) : 0;

  /// What the READs sent ahead still have to deliver.
  int get _inFlight => _ahead.fold(0, (n, r) => r.arrived ? n : n + r.length);

  /// The shortest time in which each connection answered: its round trip, as
  /// opening a file moves next to nothing.
  static final _roundTrips = Expando<Duration>();
  Duration get _roundTrip => _roundTrips[controller.tree] ?? Duration.zero;
  void _answeredIn(Duration time) {
    final known = _roundTrips[controller.tree];
    if (known == null || time < known) _roundTrips[controller.tree] = time;
  }

  /// Sends a READ and tells the ramp how long its answer took.
  Future<int> _request(Uint8List buffer, int offset, int length) async {
    final ramp = _readRamp;
    if (ramp == null) return controller.read(buffer, offset, length);
    final toCome = _inFlight + length;
    final clock = Stopwatch()..start();
    final count = await controller.read(buffer, offset, length);
    final time = clock.elapsed;
    if (count == length) {
      ramp.recordTransfer(toCome, time, roundTrip: _roundTrip);
      _answeredIn(time);
    }
    return count;
  }

  /// Dropped READs still complete on the wire; their result is ignored.
  void _dropAhead() => _ahead.clear();

  /// Keeps up to [_depth] READs in flight after [from] (or after the last one
  /// already queued). Each gets its own buffer: a dropped READ may still
  /// write into its buffer when its response arrives.
  void _fillAhead(int from) {
    final depth = _depth;
    var next = _ahead.isEmpty ? from : _ahead.last.offset + _ahead.last.length;
    while (_ahead.length < depth && next < _fileSize) {
      final size = min(min(_readRamp!.readSize, controller.maxReadSize),
          min(controller.tree.config.readBufferSize, _fileSize - next));
      if (size <= 0) break;
      // One is always under way, or a slow connection would fall silent.
      final inFlight = _inFlight;
      if (inFlight > 0 && !_readRamp.allowsAhead(inFlight, size)) break;
      final buffer = Uint8List(size);
      final result = _request(buffer, next, size);
      final ahead = _ReadAhead(next, size, buffer, result);
      // Marks errors handled for READs that end up dropped; a READ that is
      // consumed still reports its error to the reader.
      unawaited(result.then((_) => ahead.arrived = true,
          onError: (Object _) => ahead.arrived = true));
      _ahead.add(ahead);
      next += size;
    }
  }

  Future<void> _init() {
    _checkOpen();
    return _opening ??= () async {
      final clock = Stopwatch()..start();
      final size = await controller.open();
      _answeredIn(clock.elapsed);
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
      _dropAhead();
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
  Uint8List _buffer;

  void _clearReadBuffer() {
    _bufferReadPosition = 0;
    _bufferLength = 0;
  }

  Future<int> _readToBuff(int offset) async {
    await _init();
    _checkOpen();
    // A READ issued ahead that starts here is the next block; anything else
    // queued belongs to a position the reader left.
    while (_ahead.isNotEmpty && _ahead.first.offset != offset) {
      _ahead.removeFirst();
    }
    if (_ahead.isNotEmpty) {
      final ahead = _ahead.removeFirst();
      int res;
      try {
        res = await ahead.result;
      } catch (_) {
        _dropAhead();
        rethrow;
      }
      _checkOpen();
      if (res < 0) res = 0;
      if (res > ahead.length) {
        _dropAhead();
        throw FileSystemException('Invalid SMB read length', path);
      }
      _buffer = ahead.buffer;
      _bufferFilePosition = offset;
      _bufferReadPosition = 0;
      _bufferLength = res;
      if (res > 0) _fillAhead(offset + res);
      return res;
    }
    final bufferSize = controller.tree.config.readBufferSize;
    int length = min(
        _fileSize - offset, min(bufferSize, _readRamp?.readSize ?? bufferSize));
    if (length <= 0) return 0;
    if (_buffer.length < length) _buffer = Uint8List(bufferSize);
    int res = await _request(_buffer, offset, length);
    _checkOpen();
    if (res < 0) res = 0;
    if (res > length) {
      throw FileSystemException('Invalid SMB read length', path);
    }
    _bufferFilePosition = offset;
    _bufferReadPosition = 0;
    _bufferLength = res;
    if (res > 0) _fillAhead(offset + res);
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
    _dropAhead();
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
