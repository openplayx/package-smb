import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:smb_connect/src/utils/socket/socket_reader.dart';
import 'package:smb_connect/src/utils/socket/socket_writer.dart';
import 'package:test/test.dart';

/// More than the system takes while the server reads nothing.
final _much = Uint8List(32 * 1024 * 1024);

Future<(Socket client, Socket server)> _connected() async {
  final listener = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
  addTearDown(listener.close);
  final accepted = listener.first;
  final client = await Socket.connect('127.0.0.1', listener.port);
  addTearDown(client.destroy);
  final server = await accepted;
  addTearDown(server.destroy);
  server.done.ignore();
  return (client, server);
}

void main() {
  // dart:io refuses to close a socket during a flush. That error escaped, and
  // neither the flush nor `done` ended, so whoever sent something kept waiting.
  for (final breaks in [false, true]) {
    test(
        'a server that ${breaks ? 'breaks off' : 'leaves'} during a flush '
        'ends the connection', () async {
      final escaped = <Object>[];
      final ends = <Object?>[];
      Object? failure;
      await runZonedGuarded(() async {
        final (client, server) = await _connected();
        final writer = SocketWriter(client);
        SocketReader2(client, () {}, onEnd: (error) {
          ends.add(error);
          writer.abort();
        });
        writer.write(_much, 0, _much.length);
        unawaited(writer.flush().then((_) => failure = 'sent',
            onError: (Object error) => failure = error));
        if (breaks) {
          // With unread data the other side gets a reset.
          await Future<void>.delayed(const Duration(milliseconds: 100));
          server.destroy();
        } else {
          await server.close();
        }
        await Future<void>.delayed(const Duration(milliseconds: 500));
      }, (error, _) => escaped.add(error));
      expect(escaped, isEmpty);
      expect(ends, hasLength(1));
      expect(failure, isA<SocketException>());
    });
  }

  test('a connection can be closed during a flush', () async {
    final (client, _) = await _connected();
    client.add(_much);
    client.flush().ignore();
    await closeSocket(client).timeout(const Duration(seconds: 2));
    expect(() => client.port, throwsA(isA<SocketException>()));
  });
}
