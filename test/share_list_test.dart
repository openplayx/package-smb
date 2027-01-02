import 'dart:math';
import 'dart:typed_data';

import 'package:smb_connect/src/connect/dcerpc.dart';
import 'package:smb_connect/src/connect/impl/base_configuration.dart';
import 'package:smb_connect/src/connect/impl/smb2/smb2_session.dart';
import 'package:smb_connect/src/connect/impl/smb2/smb2_tree.dart';
import 'package:smb_connect/src/connect/smb_transport.dart';
import 'package:smb_connect/src/dcerpc/msrpc/msrpc_share_enum.dart';
import 'package:smb_connect/src/exceptions.dart';
import 'package:smb_connect/src/smb/ntlm_password_authenticator.dart';
import 'package:test/test.dart';

/// A pipe that hands out [answers] in pieces of at most [piece] bytes.
class _Pipe extends DcerpcBase {
  _Pipe(super.transport, super.tree, this.answers, this.piece);
  final List<Uint8List> answers;
  final int piece;
  var _left = Uint8List(0);

  @override
  Future<Uint8List> transact(Uint8List buf, int offset, int length) {
    _left = answers.removeAt(0);
    return readMore();
  }

  @override
  Future<Uint8List> readMore() async {
    final n = min(piece, _left.length);
    final part = Uint8List.sublistView(_left, 0, n);
    _left = Uint8List.sublistView(_left, n);
    return part;
  }
}

Uint8List _packet(int type, int flags, List<int> body) {
  final bytes = Uint8List(16 + body.length)..setAll(16, body);
  bytes.setAll(0, [5, 0, type, flags, 0x10]);
  ByteData.sublistView(bytes).setUint16(8, bytes.length, Endian.little);
  return bytes;
}

List<int> _long(int n) =>
    [n & 0xFF, n >> 8 & 0xFF, n >> 16 & 0xFF, n >> 24 & 0xFF];

List<int> _text(String text) {
  final bytes = [
    ..._long(text.length + 1),
    ..._long(0),
    ..._long(text.length + 1),
    for (final unit in [...text.codeUnits, 0]) ...[unit & 0xFF, unit >> 8],
  ];
  return [...bytes, ...List.filled(-bytes.length % 4, 0)];
}

/// The answer that lists [names], in fragments of [size] bytes.
Uint8List _shares(List<String> names, {int size = 4280, int result = 0}) {
  final stub = [
    ..._long(1),
    ..._long(1),
    ..._long(1),
    ..._long(names.length),
    ..._long(1),
    ..._long(names.length),
    for (final _ in names) ...[..._long(1), ..._long(0), ..._long(1)],
    for (final name in names) ...[..._text(name), ..._text('About $name')],
    ..._long(names.length),
    ..._long(0),
    ..._long(result),
  ];
  final bytes = BytesBuilder();
  for (var at = 0; at < stub.length; at += size - 24) {
    final end = min(stub.length, at + size - 24);
    bytes.add(_packet(2, (at == 0 ? 1 : 0) | (end == stub.length ? 2 : 0),
        [..._long(stub.length), 0, 0, 0, 0, ...stub.sublist(at, end)]));
  }
  return bytes.takeBytes();
}

final _bound = _packet(12, 3, [
  ...[0xB8, 0x10, 0xB8, 0x10, 1, 0, 0, 0],
  ...[2, 0, 0x41, 0], // secondary address
  ...[1, 0, 0, 0],
  ...List.filled(24, 0),
]);

void main() {
  final config = BaseConfiguration(
      credentials: NtlmPasswordAuthenticator(),
      username: '',
      password: '',
      domain: '');
  final transport = SmbTransport(config, 'nas');
  final tree =
      Smb2Tree(transport, Smb2Session(config, transport), r'IPC$', null);

  Future<List<String>> list(List<Uint8List> answers, int piece) async {
    final request = MsrpcShareEnum('nas');
    await _Pipe(transport, tree, answers, piece).sendrecv(request);
    return [for (final entry in request.getEntries()) entry.getName()];
  }

  final many = [for (var i = 0; i < 150; i++) 'Partage réseau $i'];

  test('a list of many shares is joined from its fragments', () async {
    for (final piece in [4280, 1024, 7, 1 << 20]) {
      expect(await list([_bound, _shares(many)], piece), many,
          reason: 'pieces of $piece');
    }
    expect(
        await list([
          _bound,
          _shares(['Films'])
        ], 4280),
        ['Films']);
  });

  final noList = throwsA(isA<SmbServerException>()
      .having((e) => e.problem, 'problem', SmbServerProblem.shareList));

  test('a share service without a usable answer is told apart', () async {
    await expectLater(list([Uint8List(0)], 4280), noList);
    await expectLater(list([Uint8List(64)], 4280), noList);
    final cut = _shares(many).sublist(0, 6000);
    await expectLater(list([_bound, cut], 4280), noList);
    final fault =
        _packet(3, 3, [..._long(0), ..._long(0), ..._long(0x1C010003)]);
    await expectLater(list([_bound, fault], 4280), noList);
    // Promises more shares than it lists.
    final broken = _packet(2, 3, [
      ...List.filled(8, 0),
      for (final value in [1, 1, 1, 9, 1, 9, 1]) ..._long(value),
    ]);
    await expectLater(list([_bound, broken], 4280), noList);
  });
}
