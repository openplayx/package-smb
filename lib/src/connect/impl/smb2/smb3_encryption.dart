import 'dart:typed_data';

import 'package:smb_connect/src/connect/impl/smb2/nego/encryption_negotiate_context.dart';
import 'package:smb_connect/src/connect/impl/smb2/smb3_key_derivation.dart';
import 'package:smb_connect/src/crypto/aes_aead.dart';
import 'package:smb_connect/src/exceptions.dart';

/// Encrypts the messages of one SMB3 session ([MS-SMB2] 2.2.41).
class Smb3Encryption {
  Smb3Encryption._(this.sessionId, this._seal, this._open);

  factory Smb3Encryption({
    required int sessionId,
    required int dialect,
    required int cipher,
    required Uint8List sessionKey,
    required Uint8List preauthIntegrityHash,
  }) {
    final length = switch (cipher) {
      EncryptionNegotiateContext.CIPHER_AES256_CCM ||
      EncryptionNegotiateContext.CIPHER_AES256_GCM =>
        32,
      _ => 16,
    };
    AesAead mode(Uint8List key) => switch (cipher) {
          EncryptionNegotiateContext.CIPHER_AES128_GCM ||
          EncryptionNegotiateContext.CIPHER_AES256_GCM =>
            AesGcm(key),
          _ => AesCcm(key),
        };
    return Smb3Encryption._(
      sessionId,
      mode(Smb3KeyDerivation.deriveEncryptionKey(
          dialect, sessionKey, preauthIntegrityHash, length)),
      mode(Smb3KeyDerivation.deriveDecryptionKey(
          dialect, sessionKey, preauthIntegrityHash, length)),
    );
  }

  static const headerLength = 52;
  static const _aadStart = 20;

  final int sessionId;
  final AesAead _seal, _open;

  /// The server wants the messages of this session encrypted, for all of it or
  /// for the share it is used with.
  bool active = false;

  int _messages = 0;

  /// [message] with its transform header, and room for the four bytes that
  /// precede a message on the connection.
  Uint8List wrap(Uint8List message) {
    final packet = Uint8List(4 + headerLength + message.length);
    final size = headerLength + message.length;
    final header = ByteData.sublistView(packet, 4, 4 + headerLength);
    ByteData.sublistView(packet).setUint32(0, size);
    header
      ..setUint32(0, 0xFD534D42)
      // Each key belongs to one session and one direction, so that a counter
      // never repeats a nonce.
      ..setUint64(_aadStart, ++_messages, Endian.little)
      ..setUint32(36, message.length, Endian.little)
      ..setUint16(42, 1, Endian.little)
      ..setUint64(44, sessionId, Endian.little);
    final data = Uint8List.sublistView(packet, 4 + headerLength)
      ..setAll(0, message);
    final tag = _seal.seal(
      Uint8List.sublistView(header, _aadStart, _aadStart + _seal.nonceLength),
      Uint8List.sublistView(header, _aadStart, headerLength),
      data,
    );
    packet.setRange(8, 8 + AesAead.tagLength, tag);
    return packet;
  }

  static int sessionOf(Uint8List packet) =>
      ByteData.sublistView(packet).getInt64(44, Endian.little);

  /// The message in [packet], which starts with its transform header and is
  /// decrypted in place.
  Uint8List unwrap(Uint8List packet) {
    final header = ByteData.sublistView(packet, 0, headerLength);
    final data = Uint8List.sublistView(packet, headerLength);
    if (header.getUint32(36, Endian.little) != data.length ||
        !_open.open(
          Uint8List.sublistView(
              header, _aadStart, _aadStart + _open.nonceLength),
          Uint8List.sublistView(header, _aadStart, headerLength),
          data,
          Uint8List.sublistView(packet, 4, 4 + AesAead.tagLength),
        )) {
      throw SmbException('Decryption failed');
    }
    return data;
  }
}
