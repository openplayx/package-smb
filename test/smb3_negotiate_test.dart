import 'dart:typed_data';

import 'package:smb_connect/src/connect/impl/base_configuration.dart';
import 'package:smb_connect/src/connect/impl/smb2/nego/preauth_integrity_negotiate_context.dart';
import 'package:smb_connect/src/connect/impl/smb2/nego/smb2_negotiate_request.dart';
import 'package:smb_connect/src/connect/impl/smb2/nego/smb2_negotiate_response.dart';
import 'package:smb_connect/src/connect/impl/smb2/smb2_constants.dart';
import 'package:smb_connect/src/connect/impl/smb2/smb2_signing_digest.dart';
import 'package:smb_connect/src/connect/smb_util.dart';
import 'package:smb_connect/src/dialect_version.dart';
import 'package:smb_connect/src/smb/ntlm_password_authenticator.dart';
import 'package:test/test.dart';

BaseConfiguration _config() => BaseConfiguration(
      credentials: NtlmPasswordAuthenticator(),
      username: '',
      password: '',
      domain: '',
    );

void main() {
  test('Smb2NegotiateRequest includes SMB 3.x dialects and unpadded preauth context length', () {
    final config = _config();
    expect(config.maximumVersion, DialectVersion.SMB311);

    final req = Smb2NegotiateRequest(
      config,
      Smb2Constants.SMB2_NEGOTIATE_SIGNING_ENABLED,
    );
    expect(
      req.dialects,
      containsAll([
        Smb2Constants.SMB2_DIALECT_0202,
        Smb2Constants.SMB2_DIALECT_0210,
        Smb2Constants.SMB2_DIALECT_0300,
        Smb2Constants.SMB2_DIALECT_0302,
        Smb2Constants.SMB2_DIALECT_0311,
      ]),
    );

    final buf = Uint8List(512);
    final len = req.encode(buf, 0);
    expect(len, greaterThan(Smb2Constants.SMB2_HEADER_LENGTH + 36));

    final ctxOffset = SMBUtil.readInt4(buf, Smb2Constants.SMB2_HEADER_LENGTH + 28);
    final ctxCount = SMBUtil.readInt2(buf, Smb2Constants.SMB2_HEADER_LENGTH + 32);
    // Preauthentication integrity and encryption.
    expect(ctxCount, 2);
    expect(ctxOffset, greaterThan(0));

    final ctxType = SMBUtil.readInt2(buf, ctxOffset);
    final ctxDataLen = SMBUtil.readInt2(buf, ctxOffset + 2);
    expect(ctxType, PreauthIntegrityNegotiateContext.NEGO_CTX_PREAUTH_TYPE);
    // 2 bytes HashAlgoCount + 2 bytes SaltLength + 2 bytes SHA-512 algo + 32 bytes salt = 38 (unpadded)
    expect(ctxDataLen, 38);
  });

  test('Smb2NegotiateResponse decodes SMB 3.1.1 negotiate context without RangeError', () {
    final config = _config();
    final req = Smb2NegotiateRequest(
      config,
      Smb2Constants.SMB2_NEGOTIATE_SIGNING_ENABLED,
    );
    final resp = Smb2NegotiateResponse(config);

    // Build a minimal valid SMB 3.1.1 NEGOTIATE response packet.
    final buf = Uint8List(256);
    // SMB2 header (64 bytes)
    buf.setRange(0, 4, [0xFE, 0x53, 0x4D, 0x42]);
    SMBUtil.writeInt2(64, buf, 4);
    // Body starts at 64: structureSize = 65, securityMode = 1
    SMBUtil.writeInt2(65, buf, 64);
    SMBUtil.writeInt2(Smb2Constants.SMB2_NEGOTIATE_SIGNING_ENABLED, buf, 66);
    // dialectRevision = 0x0311, negotiateContextCount = 1
    SMBUtil.writeInt2(Smb2Constants.SMB2_DIALECT_0311, buf, 68);
    SMBUtil.writeInt2(1, buf, 70);
    // maxTransactSize / maxReadSize / maxWriteSize
    SMBUtil.writeInt4(1048576, buf, 92);
    SMBUtil.writeInt4(1048576, buf, 96);
    SMBUtil.writeInt4(1048576, buf, 100);
    // securityBufferOffset = 128, securityBufferLength = 0
    SMBUtil.writeInt2(128, buf, 120);
    SMBUtil.writeInt2(0, buf, 122);
    // negotiateContextOffset = 128
    SMBUtil.writeInt4(128, buf, 124);
    // PreauthIntegrity context at offset 128: type=1, dataLen=38, reserved=0
    SMBUtil.writeInt2(PreauthIntegrityNegotiateContext.NEGO_CTX_PREAUTH_TYPE, buf, 128);
    SMBUtil.writeInt2(38, buf, 130);
    SMBUtil.writeInt4(0, buf, 132);
    // hashAlgoCount=1, saltLen=32, algo=SHA-512(1), 32 bytes salt
    SMBUtil.writeInt2(1, buf, 136);
    SMBUtil.writeInt2(32, buf, 138);
    SMBUtil.writeInt2(PreauthIntegrityNegotiateContext.HASH_ALGO_SHA512, buf, 140);

    resp.decode(buf, 0);
    resp.setReceived();
    expect(resp.isValid(req), isTrue);
    expect(resp.getSelectedDialect(), DialectVersion.SMB311);
    expect(resp.selectedPreauthHash, PreauthIntegrityNegotiateContext.HASH_ALGO_SHA512);
  });

  test('Smb2SigningDigest signs and verifies SMB 3.0.2 and SMB 3.1.1 packets', () {
    final sessionKey = Uint8List.fromList(List.generate(16, (i) => i + 1));
    final preauth = Uint8List.fromList(List.generate(64, (i) => i));

    for (final dialect in [
      Smb2Constants.SMB2_DIALECT_0300,
      Smb2Constants.SMB2_DIALECT_0302,
      Smb2Constants.SMB2_DIALECT_0311,
    ]) {
      final digest = Smb2SigningDigest(sessionKey, dialect, preauth);
      final packet = Uint8List(80);
      packet.setRange(0, 4, [0xFE, 0x53, 0x4D, 0x42]);
      digest.sign(packet, 0, packet.length, null, null);
      // verify() returns false when signature matches (true = mismatch)
      expect(digest.verify(Uint8List.fromList(packet), 0, packet.length, 0, Smb2NegotiateResponse(_config())), isFalse);
    }
  });
}
