// typedef DataBuffer = List<int>; //Uint8List;

import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:smb_connect/src/utils/extensions.dart';

abstract class SocketReader {
  final List<Uint8List> _chunks = [];
  int _chunkOffset = 0;
  int _chunkBytes = 0;

  final Socket _socket;
  SocketReader(this._socket);

  int _readedBytes() {
    return _chunkBytes - _chunkOffset;
  }

  Future<int> _readChunkFor(int bytes);

  /// Puts [bytes] in front of what has not been read yet.
  void unread(Uint8List bytes) {
    if (_chunkOffset > 0) {
      _chunks[0] = Uint8List.sublistView(_chunks[0], _chunkOffset);
      _chunkBytes -= _chunkOffset;
      _chunkOffset = 0;
    }
    _chunks.insert(0, bytes);
    _chunkBytes += bytes.length;
  }

  int available() {
    return _chunkBytes - _chunkOffset;
  }

  Future<int> read(Uint8List buffer, int offset, int length) async {
    if (length <= 0) return 0;
    var n = await _readChunkFor(length);
    if (n < length) {
      throw "Can't read $length from Socket";
      // return -1;
    }
    // int startOffset = offset, startLength = length;
    int count = 0;
    // int remain = length + _chunkOffset;
    do {
      var chunk = _chunks[0];
      if (chunk.length <= length + _chunkOffset) {
        _chunks.removeAt(0);
        _chunkBytes -= chunk.length;

        var size = chunk.length - _chunkOffset;
        arrayCopy(chunk, _chunkOffset, buffer, offset, size);
        _chunkOffset = 0;
        offset += size;
        length -= size;
        count += size;
        // remain -= chunk.length;
      } else {
        arrayCopy(chunk, _chunkOffset, buffer, offset, length);
        count += length;
        _chunkOffset += length;
        length = 0;
        // remain -= length;
      }
    } while (length > 0);
    // print(
    //     "read[$startLength]: ${buffer.toHexString2(startOffset, startLength)}");
    return count;
  }

  final Uint8List _tmpByte = Uint8List(1);

  Future<int> readByte() async {
    var res = await read(_tmpByte, 0, 1);
    return res > 0 ? _tmpByte.first : -1;
  }

  Future<int> skip(int bytes) async {
    if (bytes <= 0) return 0;
    var read = await _readChunkFor(bytes);
    if (read < 0) {
      return -1;
    }
    int length = bytes;
    // int remain = bytes + _chunkOffset;
    do {
      var chunk = _chunks[0];
      if (chunk.length <= length + _chunkOffset) {
        _chunks.removeAt(0);
        _chunkBytes -= chunk.length;

        var size = chunk.length - _chunkOffset;
        _chunkOffset = 0;
        length -= size;
        // remain -= chunk.length;
      } else {
        _chunkOffset += length;
        // remain -= length;
        length = 0;
      }
    } while (length > 0);
    // _chunkOffset = remain * -1;
    return bytes;
  }
}

class SocketReader1 extends SocketReader {
  SocketReader1(super._socket);

  // @override
  // int _readedBytes() {
  //   int res = 0;
  //   for (var chunk in _chunks) {
  //     res += chunk.length;
  //   }
  //   return res - _chunkOffset;
  // }

  @override
  Future<int> _readChunkFor(int bytes) async {
    var readed = _readedBytes();
    if (bytes <= readed) {
      return readed;
    }
    await for (final chunk in _socket) {
      _chunks.add(chunk);
      _chunkBytes += chunk.length;
      readed += chunk.length;
      if (bytes < readed) {
        // print("read chunks: ${_chunks.length}, $readed bytes (wait $bytes)");
        return readed;
      }
    }
    return -1;
  }
}

/// Closes [socket], also during a flush: dart:io refuses to close it then, and
/// it would stay open. Neither that flush nor [Socket.done] ever completes
/// after that.
Future<void> closeSocket(Socket socket) async {
  try {
    await socket.close();
  } on StateError {
    socket.destroy();
  }
}

class SocketReader2 extends SocketReader {
  final bool debugPrint;
  late StreamSubscription _subscription;

  /// A read fails when no bytes at all arrive for this long. It bounds a
  /// stall, not a whole message: a 1 MiB READ on a slow link may take many
  /// seconds and must still complete while bytes keep flowing.
  final Duration stallTimeout;
  Completer<void>? _arrival;
  bool _ended = false;

  /// Called when the connection has ended, with the error if it broke.
  /// [Socket.done] does not tell it when something was being sent.
  final void Function(Object? error)? onEnd;

  void _wake() {
    final arrival = _arrival;
    _arrival = null;
    if (arrival != null && !arrival.isCompleted) arrival.complete();
  }

  SocketReader2(super._socket, Function update,
      {this.debugPrint = false,
      this.stallTimeout = const Duration(seconds: 10),
      this.onEnd}) {
    _subscription = _socket.listen(
      (event) {
        if (debugPrint) {
          print("read[${event.length}]: ${event.toHexString()}");
          // print("listen ${event.length}");
        }
        _chunks.add(event);
        _chunkBytes += event.length;
        _wake();
        update();
      },
      onDone: () {
        if (debugPrint) {
          print("Smb Reader closed");
        }
        _ended = true;
        _wake();
        // Not before the socket is closed: what has arrived is still parsed.
        closeSocket(_socket)
            .then((_) => onEnd?.call(null), onError: (e) => onEnd?.call(e));
      },
      // An aborted connection reports its error here; without a handler it
      // escaped as an unhandled exception.
      onError: (Object error) {
        if (debugPrint) {
          print("Smb Reader error: $error");
        }
        _ended = true;
        _wake();
        _socket.destroy();
        onEnd?.call(error);
      },
      cancelOnError: true,
    );
  }

  // Waits for socket data events instead of polling: no added latency per
  // chunk, no CPU spent spinning, and no fixed ~3 s limit per message.
  @override
  Future<int> _readChunkFor(int bytes) async {
    while (_readedBytes() < bytes) {
      if (_ended) throw const SocketException('SMB connection closed');
      final arrival = _arrival ??= Completer<void>();
      try {
        await arrival.future.timeout(stallTimeout);
      } on TimeoutException {
        throw TimeoutException('No data from the SMB server', stallTimeout);
      }
    }
    return _readedBytes();
  }

  Future close() async {
    _ended = true;
    _wake();
    await _subscription.cancel();
  }
}
