import 'dart:async';
import 'dart:io';

import 'package:smb_connect/smb_connect.dart';
import 'package:test/test.dart';

void main() {
  test('SmbConnect.pingConnection connects to a custom TCP port', () async {
    final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    final accepted = Completer<int>();
    final sub = server.listen((socket) {
      if (!accepted.isCompleted) {
        accepted.complete(server.port);
      }
      socket.destroy();
    });
    addTearDown(() async {
      await sub.cancel();
      await server.close();
    });

    final ok = await SmbConnect.pingConnection(
      host: InternetAddress.loopbackIPv4.address,
      port: server.port,
      username: 'guest',
      password: '',
      domain: '',
    );

    expect(ok, isFalse);
    expect(
      await accepted.future.timeout(const Duration(seconds: 3)),
      server.port,
    );
  });
}
