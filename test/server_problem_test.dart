import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:smb_connect/smb_connect.dart';
import 'package:smb_connect/src/connect/impl/base_configuration.dart';
import 'package:smb_connect/src/connect/impl/smb2/echo/smb2_echo_request.dart';
import 'package:smb_connect/src/connect/impl/smb2/nego/encryption_negotiate_context.dart';
import 'package:smb_connect/src/connect/impl/smb2/smb2_constants.dart';
import 'package:smb_connect/src/connect/impl/smb2/smb3_encryption.dart';
import 'package:smb_connect/src/connect/impl/smb2/smb3_key_derivation.dart';
import 'package:smb_connect/src/connect/smb_transport.dart';
import 'package:smb_connect/src/crypto/aes_aead.dart';
import 'package:smb_connect/src/exceptions.dart';
import 'package:smb_connect/src/smb/ntlm_password_authenticator.dart';
import 'package:test/test.dart';

/// Answers every message with what [answer] makes of it. Null ends the
/// connection.
Future<int> _serve(
    FutureOr<Uint8List?> Function(Uint8List message) answer) async {
  final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
  addTearDown(server.close);
  server.listen((socket) {
    socket.done.ignore();
    final received = BytesBuilder();
    socket.listen((bytes) async {
      received.add(bytes);
      while (received.length >= 4) {
        final all = received.toBytes();
        final length = ByteData.sublistView(all).getUint32(0);
        if (all.length < 4 + length) return;
        received.takeBytes();
        received.add(all.sublist(4 + length));
        final reply = await answer(Uint8List.sublistView(all, 4, 4 + length));
        if (reply == null) return socket.destroy();
        socket.add([
          ...Uint8List(4)..buffer.asByteData().setUint32(0, reply.length),
          ...reply
        ]);
      }
    }, onError: (Object _) {});
  });
  return server.port;
}

Uint8List _smb2(int command, int id, int body, {int session = 0}) {
  final bytes = Uint8List(64 + body);
  ByteData.sublistView(bytes)
    ..setUint32(0, 0xFE534D42)
    ..setUint16(4, 64, Endian.little)
    ..setUint16(12, command, Endian.little)
    ..setUint16(14, 64, Endian.little) // credits
    ..setUint32(16, 1, Endian.little) // a response
    ..setUint64(24, id, Endian.little)
    ..setUint64(40, session, Endian.little);
  return bytes;
}

Uint8List _negotiated(int dialect, int id) {
  final answer = _smb2(0, id, 64);
  final view = ByteData.sublistView(answer, 64)
    ..setUint16(0, 65, Endian.little)
    ..setUint16(2, 1, Endian.little)
    ..setUint16(4, dialect, Endian.little)
    ..setUint16(56, 128, Endian.little);
  for (final limit in [28, 32, 36]) {
    view.setUint32(limit, 1 << 20, Endian.little);
  }
  return answer;
}

int _id(Uint8List message) =>
    ByteData.sublistView(message).getUint64(24, Endian.little);
int _command(Uint8List message) =>
    ByteData.sublistView(message).getUint16(12, Endian.little);

void main() {
  final config = BaseConfiguration(
      credentials: NtlmPasswordAuthenticator(),
      username: '',
      password: '',
      domain: '',
      soTimeout: 2000);
  Matcher problem(SmbServerProblem kind) => throwsA(
      isA<SmbServerException>().having((e) => e.problem, 'problem', kind));
  Future<void> connect(int port) async {
    final connection = await SmbConnect.connectAuth(
        host: '127.0.0.1',
        port: port,
        username: 'u',
        password: 'p',
        domain: '');
    await connection.close();
  }

  test('a refused connection keeps the error of the system', () async {
    final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    final port = server.port;
    await server.close();
    await expectLater(
        connect(port),
        throwsA(isA<SocketException>()
            .having((e) => e.osError, 'osError', isNotNull)));
  });

  test('tells that the server hangs up', () async {
    final port = await _serve((_) => null);
    await expectLater(connect(port), problem(SmbServerProblem.closed));
  });

  test('tells that the server is too old', () async {
    final port = await _serve((message) {
      // None of the offered versions.
      final answer = Uint8List(37)..setRange(0, 32, message);
      answer[9] = 0x80;
      answer[32] = 1;
      answer[33] = answer[34] = 0xFF;
      return answer;
    });
    await expectLater(connect(port), problem(SmbServerProblem.oldProtocol));
  });

  test('tells that the answer makes no sense', () async {
    final port = await _serve((message) => _negotiated(0x0999, 0));
    await expectLater(connect(port), problem(SmbServerProblem.unsupported));
  });

  test('a server that hangs up on SMB1 is asked in SMB2', () async {
    var hungUp = 0;
    final ids = <int>[];
    final port = await _serve((message) {
      if (message[0] == 0xFF) {
        hungUp++;
        return null;
      }
      ids.add(_id(message));
      return _command(message) == 0
          ? _negotiated(0x0210, _id(message))
          : _smb2(13, _id(message), 4)
        ..[64] = _command(message) == 0 ? 65 : 4;
    });
    final transport = SmbTransport(config, '127.0.0.1', port);
    addTearDown(transport.close);
    await transport.ensureConnected();
    await transport.sendrecv(Smb2EchoRequest(config));
    expect(hungUp, 1);
    expect(ids, [0, 1]);
  });

  test('SMB 2.0.2 chosen in the first answer goes on with message 1', () async {
    final ids = <int>[];
    final port = await _serve((message) {
      if (message[0] == 0xFF) return _negotiated(0x0202, 0);
      ids.add(_id(message));
      return _smb2(13, _id(message), 4)..[64] = 4;
    });
    final transport = SmbTransport(config, '127.0.0.1', port);
    addTearDown(transport.close);
    await transport.ensureConnected();
    await transport.sendrecv(Smb2EchoRequest(config));
    expect(ids, [1]);
  });

  group('in an encrypted session', () {
    const session = 0x1122334455667788;
    final key = Uint8List.fromList(List.generate(16, (i) => i));
    final hash = Uint8List.fromList(List.generate(64, (i) => i));
    const dialect = Smb2Constants.SMB2_DIALECT_0311;

    Future<(SmbTransport, List<int>)> start(
        Uint8List Function(Uint8List plain, Uint8List Function(Uint8List) seal)
            answer) async {
      final fromClient =
          AesGcm(Smb3KeyDerivation.deriveEncryptionKey(dialect, key, hash));
      final toClient =
          AesGcm(Smb3KeyDerivation.deriveDecryptionKey(dialect, key, hash));
      final starts = <int>[];
      var sent = 0;
      final port = await _serve((message) {
        if (message[0] == 0xFF) return _negotiated(0x02FF, 0);
        starts.add(message[0]);
        if (message[0] == 0xFE) return _negotiated(0x0210, _id(message));
        final data = Uint8List.fromList(message.sublist(52));
        expect(
            fromClient.open(message.sublist(20, 32), message.sublist(20, 52),
                data, message.sublist(4, 20)),
            isTrue);
        return answer(data, (plain) {
          final packet =
              Uint8List.fromList([...message.sublist(0, 52), ...plain]);
          ByteData.sublistView(packet)
            ..setUint64(20, 1000 + sent++, Endian.little)
            ..setUint32(36, plain.length, Endian.little);
          packet.setRange(
              4,
              20,
              toClient.seal(packet.sublist(20, 32), packet.sublist(20, 52),
                  Uint8List.sublistView(packet, 52)));
          return packet;
        });
      });
      final transport = SmbTransport(config, '127.0.0.1', port);
      addTearDown(transport.close);
      await transport.ensureConnected();
      transport.addEncryption(Smb3Encryption(
          sessionId: session,
          dialect: dialect,
          cipher: EncryptionNegotiateContext.CIPHER_AES128_GCM,
          sessionKey: key,
          preauthIntegrityHash: hash));
      transport.encryptSession(session);
      return (transport, starts);
    }

    Future<void> echo(SmbTransport transport) =>
        transport.sendrecv(Smb2EchoRequest(config)..setSessionId(session));
    Uint8List reply(Uint8List request) =>
        _smb2(13, _id(request), 4, session: session)..[64] = 4;

    test('messages go and come encrypted', () async {
      final (transport, starts) =
          await start((plain, seal) => seal(reply(plain)));
      await echo(transport);
      await echo(transport);
      expect(starts, [0xFE, 0xFD, 0xFD]);
    });

    test('an answer without encryption ends the connection', () async {
      final (transport, _) = await start((plain, seal) => reply(plain));
      await expectLater(echo(transport), throwsA(isA<SocketException>()));
      expect(transport.isClosed, isTrue);
    });

    test('a changed answer ends the connection', () async {
      final (transport, _) =
          await start((plain, seal) => seal(reply(plain))..[60] ^= 1);
      await expectLater(echo(transport), throwsA(isA<SocketException>()));
      expect(transport.isClosed, isTrue);
    });
  });
}
