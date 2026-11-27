import 'dart:typed_data';
import 'package:smb_connect/src/connect/impl/base_configuration.dart';
import 'package:smb_connect/src/connect/impl/smb2/io/smb2_read_request.dart';
import 'package:smb_connect/src/connect/impl/smb2/nego/smb2_negotiate_request.dart';
import 'package:smb_connect/src/connect/impl/smb2/nego/smb2_negotiate_response.dart';
import 'package:smb_connect/src/connect/impl/smb2/smb2_constants.dart';
import 'package:smb_connect/src/connect/impl/smb2/smb2_credit_window.dart';
import 'package:smb_connect/src/smb/ntlm_password_authenticator.dart';
import 'package:smb_connect/src/utils/extensions.dart';
import 'package:test/test.dart';

void main() {
  BaseConfiguration config() => BaseConfiguration(
      credentials: NtlmPasswordAuthenticator(),
      username: '',
      password: '',
      domain: '');
  test('large reads reserve consecutive message ids and consume real credits',
      () {
    final w = Smb2CreditWindow()..grant(32);
    expect(w.reserve(16), 2);
    expect(w.available, 16);
    expect(w.reserve(1), 18);
    expect(w.available, 15);
    w.grant(17);
    expect(w.reserve(32), 19);
    expect(w.available, 0);
    expect(w.nextMessageId, 51);
    expect(() => w.reserve(1), throwsStateError);
    expect(w.nextMessageId, 51);
  });
  test('READ credit charges and payload length are encoded correctly', () {
    for (final size in [1, 65536, 65537, 262144, 1048576]) {
      final r = Smb2ReadRequest(config(), Uint8List(16), Uint8List(size), 0,
          readLength: size, offset: 1073741824);
      expect(r.getCreditCost(), (size + 65535) ~/ 65536);
      r.creditCharge = r.getCreditCost();
      r.credit = 32;
      final encoded = Uint8List(256);
      r.encode(encoded, 4);
      final view = ByteData.sublistView(encoded);
      expect(view.getUint16(10, Endian.little), r.getCreditCost());
      expect(view.getUint32(72, Endian.little), size);
      expect(view.getUint64(76, Endian.little), 1073741824);
    }
  });
  test(
      'compound requests reserve every child id and fail atomically on shortage',
      () {
    final first = Smb2ReadRequest(
        config(), Uint8List(16), Uint8List(1048576), 0,
        readLength: 1048576);
    final second = Smb2ReadRequest(config(), Uint8List(16), Uint8List(65536), 0,
        readLength: 65536);
    first.chain(second);
    final window = Smb2CreditWindow()..grant(16);
    expect(() => window.prepare(first, multiCredit: true), throwsStateError);
    expect(window.available, 16);
    expect(window.nextMessageId, 2);
    window.grant(1);
    window.prepare(first, multiCredit: true);
    expect(first.getMid(), 2);
    expect(second.getMid(), 18);
    expect(first.creditCharge, 16);
    expect(second.creditCharge, 1);
    expect(window.available, 0);
  });
  test('negotiated server limit and non-multicredit fallback constrain READ',
      () {
    for (final entry in [
      (0x210, 4, 8 * 1024 * 1024, 1024 * 1024),
      (0x210, 4, 262144, 262144),
      (0x210, 0, 8 * 1024 * 1024, 65536),
      (0x202, 0, 8 * 1024 * 1024, 65536)
    ]) {
      final c = config();
      final req = Smb2NegotiateRequest(c, 0);
      final resp = Smb2NegotiateResponse(c)
        ..dialectRevision = entry.$1
        ..capabilities = entry.$2
        ..maxReadSize = entry.$3
        ..maxWriteSize = 1048576
        ..maxTransactSize = 1048576;
      resp.setReceived();
      expect(resp.isValid(req), isTrue);
      expect(resp.maxReadSize, entry.$4);
    }
  });
  test('SMB2.1 advertises large MTU only with supported dialects', () {
    final r = Smb2NegotiateRequest(config(), 0);
    expect(r.capabilities & Smb2Constants.SMB2_GLOBAL_CAP_LARGE_MTU, isNonZero);
  });
  test('bulk byte copies preserve slices and overlapping source data', () {
    final source = Uint8List.fromList([0, 1, 2, 3, 4, 5, 6, 7]);
    byteArrayCopy(
        src: source, srcOffset: 0, dst: source, dstOffset: 2, length: 6);
    expect(source, [0, 1, 0, 1, 2, 3, 4, 5]);
    final target = Uint8List(12)..fillRange(0, 12, 255);
    arrayCopy(source, 2, target, 3, 6);
    expect(target.sublist(3, 9), [0, 1, 2, 3, 4, 5]);
    expect(target.sublist(9), [255, 255, 255]);
  });
}
