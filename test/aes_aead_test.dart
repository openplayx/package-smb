import 'dart:math';
import 'dart:typed_data';

import 'package:pointycastle/export.dart';
import 'package:smb_connect/src/crypto/aes_aead.dart';
import 'package:test/test.dart';

Uint8List _hex(String text) => Uint8List.fromList([
      for (var i = 0; i < text.length; i += 2)
        int.parse(text.substring(i, i + 2), radix: 16)
    ]);

void main() {
  final random = Random(541);
  Uint8List bytes(int n) =>
      Uint8List.fromList(List.generate(n, (_) => random.nextInt(256)));

  test('AES-GCM gives the published result (test case 4 of the GCM paper)', () {
    final data = _hex('d9313225f88406e5a55909c5aff5269a86a7a9531534f7da2e4c303d'
        '8a318a721c3c0c95956809532fcf0e2449a6b525b16aedf5aa0de657ba637b39');
    final tag = AesGcm(_hex('feffe9928665731c6d6a8f9467308308')).seal(
        _hex('cafebabefacedbaddecaf888'),
        _hex('feedfacedeadbeeffeedfacedeadbeefabaddad2'),
        data);
    expect(
        data,
        _hex('42831ec2217774244b7221b784d0d49ce3aa212f2c02a4e035c17e2329aca12e'
            '21d514b25466931c7d8f6a5aac84aa051ba30b396a0aac973d58e091'));
    expect(tag, _hex('5bc94fbc3221a5db94fae95ae7121a47'));
  });

  final modes = <String, (AesAead Function(Uint8List), BlockCipher Function())>{
    'GCM': (AesGcm.new, () => GCMBlockCipher(AESEngine())),
    'CCM': (AesCcm.new, () => CCMBlockCipher(AESEngine())),
  };
  for (final MapEntry(key: name, value: (ours, reference)) in modes.entries) {
    test('AES-$name agrees with pointycastle and refuses changed data', () {
      for (final keyLength in [16, 32]) {
        for (final length in [1, 15, 16, 17, 64, 100, 4096, 70001]) {
          final key = bytes(keyLength), aad = bytes(32), plain = bytes(length);
          final mode = ours(key);
          final nonce = bytes(mode.nonceLength);
          final expected = (reference() as AEADBlockCipher
                ..init(
                    true, AEADParameters(KeyParameter(key), 128, nonce, aad)))
              .process(plain);

          final data = Uint8List.fromList(plain);
          final tag = mode.seal(nonce, aad, data);
          expect([...data, ...tag], expected, reason: '$keyLength/$length');

          final changed = Uint8List.fromList(data)..[length ~/ 2] ^= 1;
          expect(mode.open(nonce, aad, changed, tag), isFalse);
          final otherAad = Uint8List.fromList(aad)..[3] ^= 1;
          expect(mode.open(nonce, otherAad, Uint8List.fromList(data), tag),
              isFalse);
          expect(mode.open(nonce, aad, data, tag), isTrue);
          expect(data, plain);
        }
      }
    });
  }
}
