import 'dart:async';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:smb_connect/src/connect/impl/base_configuration.dart';
import 'package:smb_connect/src/connect/impl/smb2/io/smb2_read_request.dart';
import 'package:smb_connect/src/connect/impl/smb2/io/smb2_read_response.dart';
import 'package:smb_connect/src/connect/impl/smb2/smb2_constants.dart';
import 'package:smb_connect/src/connect/smb_transport.dart';
import 'package:smb_connect/src/smb/ntlm_password_authenticator.dart';
import 'package:test/test.dart';

const _size = 64 * 1024;

/// Speaks just enough SMB 2.1 to negotiate and hands every READ to [onRead].
class _Server {
  _Server._(this._server, this._onRead) {
    _server.listen(_serve);
  }

  static Future<_Server> start(
      void Function(Socket socket, int id, int number) onRead) async {
    final server = _Server._(
        await ServerSocket.bind(InternetAddress.loopbackIPv4, 0), onRead);
    addTearDown(server._server.close);
    return server;
  }

  final ServerSocket _server;
  final void Function(Socket socket, int id, int number) _onRead;

  static Uint8List _message(int command, int id, int body) {
    final bytes = Uint8List(4 + 64 + body);
    final view = ByteData.sublistView(bytes);
    view.setUint32(0, 64 + body);
    bytes.setAll(4, [0xFE, 0x53, 0x4D, 0x42]);
    view.setUint16(8, 64, Endian.little);
    view.setUint16(16, command, Endian.little);
    view.setUint16(18, 64, Endian.little); // credits
    view.setUint32(20, 1, Endian.little); // a response
    view.setUint64(28, id, Endian.little);
    return bytes;
  }

  static Uint8List _negotiated(int dialect, int id) {
    final answer = _message(0, id, 64);
    final view = ByteData.sublistView(answer, 68);
    view.setUint16(0, 65, Endian.little);
    view.setUint16(2, 1, Endian.little);
    view.setUint16(4, dialect, Endian.little);
    view.setUint32(24, Smb2Constants.SMB2_GLOBAL_CAP_LARGE_MTU, Endian.little);
    for (final limit in [28, 32, 36]) {
      view.setUint32(limit, 1 << 20, Endian.little);
    }
    view.setUint16(56, 128, Endian.little);
    return answer;
  }

  /// A whole answer to a READ of [_size] bytes.
  static Uint8List read(int id) {
    final answer = _message(8, id, 16 + _size);
    final view = ByteData.sublistView(answer, 68);
    view.setUint16(0, 17, Endian.little);
    answer[70] = 80;
    view.setUint32(4, _size, Endian.little);
    return answer;
  }

  void _serve(Socket socket) {
    socket.done.ignore();
    final received = BytesBuilder();
    var reads = 0;
    socket.listen((bytes) {
      received.add(bytes);
      while (received.length >= 4) {
        final all = received.toBytes();
        final view = ByteData.sublistView(all);
        final length = view.getUint32(0) + 4;
        if (all.length < length) return;
        received.takeBytes();
        received.add(all.sublist(length));
        if (all[4] == 0xFF) {
          // The first message asks in SMB1 which versions there are.
          socket.add(_negotiated(Smb2Constants.SMB2_DIALECT_ANY, 0));
          continue;
        }
        final id = view.getUint64(28, Endian.little);
        if (view.getUint16(16, Endian.little) == 0) {
          socket.add(_negotiated(0x210, id));
        } else {
          _onRead(socket, id, ++reads);
        }
      }
    }, onError: (Object _) {});
  }
}

void main() {
  final config = BaseConfiguration(
      credentials: NtlmPasswordAuthenticator(),
      username: '',
      password: '',
      domain: '',
      soTimeout: 1000,
      responseTimeout: 4000);

  Future<(SmbTransport, List<Object?>)> connect(_Server server,
      [BaseConfiguration? other]) async {
    final transport =
        SmbTransport(other ?? config, '127.0.0.1', server._server.port);
    final disconnects = <Object?>[];
    transport.onDisconnect = disconnects.add;
    expect(await transport.ensureConnected(), isTrue);
    return (transport, disconnects);
  }

  /// One entry for every time a READ ends; the whole answer or its error.
  List<Object> read(SmbTransport transport, int count) {
    final results = <Object>[];
    for (var i = 0; i < count; i++) {
      unawaited(transport
          .sendrecvPipelined<Smb2ReadResponse>(Smb2ReadRequest(
              config, Uint8List(16), Uint8List(_size), 0,
              readLength: _size))
          .then(results.add, onError: (Object e) => results.add(e)));
    }
    return results;
  }

  Future<void> settle() =>
      Future<void>.delayed(const Duration(milliseconds: 500));

  test('every waiting request fails at once when an answer breaks off',
      () async {
    final server = await _Server.start((socket, id, number) async {
      // The first answer is whole, the second one breaks off.
      if (number == 1) {
        socket.add(_Server.read(id));
      } else if (number == 2) {
        socket.add(_Server.read(id).sublist(0, 1000));
        await socket.flush();
        await Future<void>.delayed(const Duration(milliseconds: 100));
        socket.destroy();
      }
    });
    final (transport, disconnects) = await connect(server);
    final results = read(transport, 4);
    await settle();
    expect(results, hasLength(4));
    expect(results.whereType<Smb2ReadResponse>(), hasLength(1));
    expect(results.whereType<SocketException>(), hasLength(3));
    expect(transport.isClosed, isTrue);
    expect(disconnects, hasLength(1));
  });

  test('closing the connection ends the answer that is arriving', () async {
    final server = await _Server.start(
        (socket, id, number) => socket.add(_Server.read(id).sublist(0, 1000)));
    final (transport, disconnects) = await connect(server);
    final results = read(transport, 2);
    await Future<void>.delayed(const Duration(milliseconds: 100));
    expect(results, isEmpty);
    await transport.close();
    await settle();
    expect(results, hasLength(2));
    expect(results.whereType<SocketException>(), hasLength(2));
    expect(disconnects, hasLength(1));
  });

  test('another connection goes on', () async {
    final waiting = <(Socket, int)>[];
    final server = await _Server.start((socket, id, number) {
      waiting.add((socket, id));
      socket.add(_Server.read(id).sublist(0, 1000));
    });
    final (first, _) = await connect(server);
    final broken = read(first, 1);
    await Future<void>.delayed(const Duration(milliseconds: 100));
    final (second, disconnects) = await connect(server);
    final whole = read(second, 1);
    await Future<void>.delayed(const Duration(milliseconds: 100));
    waiting.first.$1.destroy();
    await Future<void>.delayed(const Duration(milliseconds: 100));
    waiting.last.$1.add(_Server.read(waiting.last.$2).sublist(1000));
    await settle();
    expect(broken.single, isA<SocketException>());
    expect(whole.single, isA<Smb2ReadResponse>());
    expect(second.isClosed, isFalse);
    expect(disconnects, isEmpty);
    await second.close();
  });

  test('a transfer that goes silent is given up early', () async {
    final server = await _Server.start((socket, id, number) {
      if (number == 1) socket.add(_Server.read(id));
    });
    final (transport, _) = await connect(server);
    final results = read(transport, 2);
    await Future<void>.delayed(const Duration(milliseconds: 700));
    expect(results.single, isA<Smb2ReadResponse>());
    await Future<void>.delayed(const Duration(milliseconds: 800));
    expect(results, hasLength(2));
    expect(results.last, isA<TimeoutException>());
    await transport.close();
  });

  test('a silent connection also ends requests that came later', () async {
    final server = await _Server.start((socket, id, number) {
      if (number == 1) socket.add(_Server.read(id));
    });
    final (transport, disconnects) = await connect(
        server,
        BaseConfiguration(
            credentials: NtlmPasswordAuthenticator(),
            username: '',
            password: '',
            domain: '',
            soTimeout: 1500,
            responseTimeout: 6000));
    final first = read(transport, 2);
    // Alone, this one would get the whole response timeout.
    await Future<void>.delayed(const Duration(milliseconds: 1200));
    final later = read(transport, 1);
    expect(first, hasLength(1));
    await Future<void>.delayed(const Duration(milliseconds: 700));
    expect(first, hasLength(2));
    expect(later, hasLength(1));
    expect(transport.isClosed, isTrue);
    expect(disconnects, hasLength(1));
  });

  test('a slow transfer is waited for', () async {
    final server = await _Server.start((socket, id, number) async {
      // The second answer comes late, while the first one is arriving.
      if (number == 1) {
        final answer = _Server.read(id);
        for (var at = 0; at < answer.length; at += 16384) {
          socket.add(answer.sublist(at, min(at + 16384, answer.length)));
          await Future<void>.delayed(const Duration(milliseconds: 400));
        }
        socket.add(_Server.read(id + 1));
      }
    });
    final (transport, disconnects) = await connect(server);
    final results = read(transport, 2);
    await Future<void>.delayed(const Duration(milliseconds: 2600));
    expect(results, hasLength(2));
    expect(results, everyElement(isA<Smb2ReadResponse>()));
    expect(disconnects, isEmpty);
    await transport.close();
  });

  test('a server that was quiet may take longer to answer', () async {
    final server = await _Server.start((socket, id, number) async {
      await Future<void>.delayed(const Duration(milliseconds: 2000));
      socket.add(_Server.read(id));
    });
    final (transport, _) = await connect(server);
    await Future<void>.delayed(const Duration(milliseconds: 1100));
    final results = read(transport, 1);
    await Future<void>.delayed(const Duration(milliseconds: 2500));
    expect(results.single, isA<Smb2ReadResponse>());
    await transport.close();
  });
}
