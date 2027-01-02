import 'package:smb_connect/src/exceptions.dart';
import 'package:smb_connect/src/smb/nt_status.dart';
import 'dart:typed_data';

import 'package:smb_connect/src/connect/smb_transport.dart';
import 'package:smb_connect/src/connect/smb_tree.dart';
import 'package:smb_connect/src/dcerpc/dcerpc_bind.dart';
import 'package:smb_connect/src/dcerpc/dcerpc_binding.dart';
import 'package:smb_connect/src/dcerpc/dcerpc_constants.dart';
import 'package:smb_connect/src/dcerpc/dcerpc_message.dart';
import 'package:smb_connect/src/dcerpc/ndr/ndr_buffer.dart';
import 'package:smb_connect/src/fixes/atomic_integer.dart';
import 'package:smb_connect/src/smb_constants.dart';

enum DcerpcState { none, binding, bind }

abstract class DcerpcBase {
  /// The pipe should be opened read-only.
  static const int PIPE_TYPE_RDONLY = SmbConstants.O_RDONLY;

  /// The pipe should be opened only for writing.
  static const int PIPE_TYPE_WRONLY = SmbConstants.O_WRONLY;

  /// The pipe should be opened for both reading and writing.
  static const int PIPE_TYPE_RDWR = SmbConstants.O_RDWR;

  /// Pipe operations should behave like the <code>CallNamedPipe</code> Win32 Named Pipe function.
  static const int PIPE_TYPE_CALL = 0x0100;

  /// Pipe operations should behave like the <code>TransactNamedPipe</code> Win32 Named Pipe function.
  static const int PIPE_TYPE_TRANSACT = 0x0200;

  /// Pipe is used for DCE
  static const int PIPE_TYPE_DCE_TRANSACT = 0x0200 | 0x0400;

  /// Pipe should use it's own exclusive transport connection
  static const int PIPE_TYPE_UNSHARED = 0x800;

  /* This 0x20000 bit is going to get chopped! */
  static const int pipeFlags =
      (0x2019F << 16) | PIPE_TYPE_RDWR | PIPE_TYPE_DCE_TRANSACT;
  static const int pipeAccess = (pipeFlags & 7) | 0x20000;
  static const maxRecv = 4280;

  final SmbTransport transport;
  final SmbTree tree;
  // final int access;
  DcerpcState _state = DcerpcState.none;
  final AtomicInteger _msgNum = AtomicInteger();

  DcerpcBase(this.transport, this.tree);

  Future<void> bind() async {
    _state = DcerpcState.binding;
    var url =
        "ncacn_np:${transport.host}[endpoint=\\PIPE\\srvsvc,address=${transport.host}]";
    DcerpcMessage bind = DcerpcBind(binding: parseBinding(url));
    await sendrecv(bind);
  }

  /// Sends [msg] and decodes the answer into it. Throws an [SmbException]
  /// when the server has no usable answer.
  Future<void> sendrecv(DcerpcMessage msg) async {
    if (_state == DcerpcState.none) {
      await bind();
    }
    final out = transport.config.bufferCache.getBuffer();
    final Uint8List answer;
    try {
      NdrBuffer buf = NdrBuffer(out, 0);
      msg.flags = 3;
      msg.callId = _msgNum.incrementAndGet();
      msg.encode(buf);
      answer = await _wholeAnswer(await transact(out, 0, msg.length));
    } finally {
      transport.config.bufferCache.releaseBuffer(out);
    }
    try {
      msg.decode(NdrBuffer(answer, 0));
    } catch (e) {
      throw SmbServerException(SmbServerProblem.shareList, "$e");
    }
    if (msg.result == 0) return;
    const accessDenied = 5;
    if (msg.result == accessDenied) {
      throw SmbException.code(NtStatus.NT_STATUS_ACCESS_DENIED);
    }
    throw SmbServerException(
        SmbServerProblem.shareList, "The share service answered ${msg.result}");
  }

  /// Joins the fragments of an answer that starts with [received]. A long one,
  /// such as the list of many shares, comes in several, and a fragment may
  /// need more than one read.
  Future<Uint8List> _wholeAnswer(Uint8List received) async {
    const headerLength = 16, responseHeaderLength = 24, limit = 16 << 20;
    final answer = BytesBuilder(copy: false);
    var left = received;
    Future<void> need(int bytes) async {
      while (left.length < bytes) {
        final more = await readMore();
        if (more.isEmpty) {
          throw SmbServerException(
              SmbServerProblem.shareList, "The share service did not answer");
        }
        left = (BytesBuilder(copy: false)
              ..add(left)
              ..add(more))
            .takeBytes();
      }
    }

    while (true) {
      await need(headerLength);
      final flags = left[3], length = left[8] | left[9] << 8;
      if (length < headerLength ||
          answer.isNotEmpty && length < responseHeaderLength ||
          answer.length > limit) {
        throw SmbServerException(
            SmbServerProblem.shareList, "Invalid answer of the share service");
      }
      await need(length);
      answer.add(Uint8List.sublistView(
          left, answer.isEmpty ? 0 : responseHeaderLength, length));
      left = Uint8List.sublistView(left, length);
      if (flags & DcerpcConstants.DCERPC_LAST_FRAG != 0) {
        return answer.takeBytes();
      }
    }
  }

  /// Writes a request to the pipe and returns the start of the answer.
  Future<Uint8List> transact(Uint8List buf, int offset, int length);

  /// What follows in the pipe.
  Future<Uint8List> readMore();

  static DcerpcBinding parseBinding(String str) {
    int state, mark, si;
    var arr = str;
    String? proto, key;
    DcerpcBinding? binding;

    state = mark = si = 0;
    do {
      var ch = arr[si];

      switch (state) {
        case 0:
          if (ch == ':') {
            proto = str.substring(mark, si);
            mark = si + 1;
            state = 1;
          }
          break;
        case 1:
          if (ch == '\\') {
            mark = si + 1;
            break;
          }
          state = 2;
        case 2:
          if (ch == '[') {
            String server = str.substring(mark, si).trim();
            if (server.isEmpty) {
              // this can also be a v6 address within brackets, look ahead required
              int nexts = str.indexOf('[', si + 1);
              int nexte = str.indexOf(']', si);
              if (nexts >= 0 && nexte >= 0 && nexte == nexts - 1) {
                server = str.substring(si, nexte + 1);
                si = nexts;
              } else {
                server = "127.0.0.1";
              }
            }
            binding = DcerpcBinding(proto, server);
            mark = si + 1;
            state = 5;
          }
          break;
        case 5:
          if (ch == '=') {
            key = str.substring(mark, si).trim();
            mark = si + 1;
          } else if (ch == ',' || ch == ']') {
            String val = str.substring(mark, si).trim();
            mark = si + 1;
            key ??= "endpoint";
            if (binding != null) {
              binding.setOption(key, val);
            }
            key = null;
          }
          break;
        default:
          si = arr.length;
      }

      si++;
    } while (si < arr.length);

    if (binding == null || binding.getEndpoint() == null) {
      throw DcerpcException("Invalid binding URL: $str");
    }

    return binding;
  }
}
