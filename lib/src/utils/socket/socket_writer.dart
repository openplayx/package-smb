import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:smb_connect/src/utils/extensions.dart';

class SocketWriter {
  final bool debugPrint;
  final Socket _socket;

  SocketWriter(this._socket, {this.debugPrint = false});

  int lastWrite = 0;

  // A Dart socket rejects add() while a flush is in progress ("StreamSink is
  // bound to a stream"). With several SMB requests in flight a send can start
  // while another one flushes, so writes made during a flush wait in
  // [_pending] and that flush drains them, in order, before it completes.
  final List<Uint8List> _pending = [];
  Future<void>? _flushing;
  final _aborted = Completer<void>();

  /// Ends a flush that is in progress with an error. By itself it would never
  /// complete once the socket is destroyed.
  void abort() {
    if (!_aborted.isCompleted) _aborted.complete();
  }

  /// Synchronous so a write to a closed socket throws to the caller instead of
  /// becoming an unhandled async error (which left requests waiting on
  /// responses that could never arrive).
  void write(Uint8List buffer, int offset, int length) {
    var buf = Uint8List.view(buffer.buffer, offset, length);
    if (_flushing != null) {
      _pending.add(buf);
    } else {
      _socket.add(buf);
    }
    lastWrite += buf.length;
    if (debugPrint) {
      print("write[$length]: ${buf.toHexString2(offset, length)}");
    }
  }

  Future<void> flush() {
    if (debugPrint) {
      print("write flush $lastWrite");
    }
    return _flushing ??= _drain();
  }

  Future<void> _drain() async {
    try {
      while (true) {
        await Future.any([_socket.flush(), _aborted.future]);
        if (_aborted.isCompleted) {
          throw const SocketException('SMB connection closed');
        }
        if (_pending.isEmpty) break;
        for (final buf in _pending) {
          _socket.add(buf);
        }
        _pending.clear();
      }
      lastWrite = 0;
    } finally {
      _pending.clear();
      _flushing = null;
    }
  }
}
