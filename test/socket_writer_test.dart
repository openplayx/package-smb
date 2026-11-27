import 'dart:io';
import 'dart:typed_data';

import 'package:smb_connect/src/utils/socket/socket_writer.dart';
import 'package:test/test.dart';

void main() {
  test('write to a closed socket throws to the caller', () async {
    final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(server.close);
    server.listen((peer) => peer.destroy());
    final socket = await Socket.connect(server.address, server.port);
    final writer = SocketWriter(socket);
    // SocketReader2 closes the socket when the peer ends the stream.
    await socket.close();

    // Previously `write` was `async void`, so this error escaped as an
    // unhandled exception and the request then waited for a response that
    // could never arrive.
    // Checked synchronously: `throwsStateError` would also accept the Future
    // an `async` body returns at runtime.
    Object? thrown;
    try {
      writer.write(Uint8List(8), 0, 8);
    } catch (error) {
      thrown = error;
    }
    expect(thrown, isStateError);
  });
}
