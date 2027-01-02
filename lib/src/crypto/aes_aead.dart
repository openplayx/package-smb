import 'dart:typed_data';

/// AES-GCM and AES-CCM for SMB3 messages. The libraries this package already
/// uses need 50 to 330 ms for 1 MiB on a fast desktop, too slow to play films
/// on a television; the tests compare this code with them.
abstract class AesAead {
  AesAead(Uint8List key) : _aes = _Aes(key);

  static const tagLength = 16;

  final _Aes _aes;

  /// Length of the part of the nonce field that the mode uses.
  int get nonceLength;

  /// Encrypts [data] in place and returns the tag.
  Uint8List seal(Uint8List nonce, Uint8List aad, Uint8List data);

  /// Decrypts [data] in place. False when [tag] does not match: the data must
  /// not be used then.
  bool open(Uint8List nonce, Uint8List aad, Uint8List data, Uint8List tag);

  static bool _same(Uint8List a, Uint8List b) {
    if (a.length != b.length) return false;
    var difference = 0;
    for (var i = 0; i < a.length; i++) {
      difference |= a[i] ^ b[i];
    }
    return difference == 0;
  }
}

class AesGcm extends AesAead {
  AesGcm(super.key) {
    final h = ByteData(16);
    _aes.encryptBlock(h, h);
    _buildTable(h.getUint64(0), h.getUint64(8));
  }

  @override
  int get nonceLength => 12;

  // The hash key times every value of a byte (Shoup's 8-bit tables).
  final _high = Int64List(256), _low = Int64List(256);
  static final _reduction = _buildReduction();

  static Int64List _buildReduction() {
    final table = Int64List(256);
    for (var i = 0; i < 256; i++) {
      var high = 0, low = i;
      for (var bit = 0; bit < 8; bit++) {
        final carry = low & 1;
        low = (low >>> 1) | (high << 63);
        high = high >>> 1;
        if (carry != 0) high ^= 0xE1 << 56;
      }
      table[i] = high;
    }
    return table;
  }

  void _buildTable(int high, int low) {
    _high[128] = high;
    _low[128] = low;
    for (var i = 64; i > 0; i >>= 1) {
      final carry = low & 1;
      low = (low >>> 1) | (high << 63);
      high = high >>> 1;
      if (carry != 0) high ^= 0xE1 << 56;
      _high[i] = high;
      _low[i] = low;
    }
    for (var i = 2; i < 256; i <<= 1) {
      for (var j = 1; j < i; j++) {
        _high[i + j] = _high[i] ^ _high[j];
        _low[i + j] = _low[i] ^ _low[j];
      }
    }
  }

  int _hashHigh = 0, _hashLow = 0;

  void _multiply() {
    final tableHigh = _high, tableLow = _low, reduction = _reduction;
    final inHigh = _hashHigh, inLow = _hashLow;
    var index = inLow & 0xFF;
    var high = tableHigh[index], low = tableLow[index];
    for (var shift = 8; shift < 64; shift += 8) {
      final out = low & 0xFF;
      index = (inLow >>> shift) & 0xFF;
      low = ((low >>> 8) | (high << 56)) ^ tableLow[index];
      high = (high >>> 8) ^ reduction[out] ^ tableHigh[index];
    }
    for (var shift = 0; shift < 64; shift += 8) {
      final out = low & 0xFF;
      index = (inHigh >>> shift) & 0xFF;
      low = ((low >>> 8) | (high << 56)) ^ tableLow[index];
      high = (high >>> 8) ^ reduction[out] ^ tableHigh[index];
    }
    _hashHigh = high;
    _hashLow = low;
  }

  void _hash(Uint8List data) {
    final view = ByteData.sublistView(data);
    final whole = data.length & ~15;
    for (var i = 0; i < whole; i += 16) {
      _hashHigh ^= view.getUint64(i);
      _hashLow ^= view.getUint64(i + 8);
      _multiply();
    }
    if (whole < data.length) {
      final last = Uint8List(16)..setRange(0, data.length - whole, data, whole);
      final rest = ByteData.sublistView(last);
      _hashHigh ^= rest.getUint64(0);
      _hashLow ^= rest.getUint64(8);
      _multiply();
    }
  }

  Uint8List _tag(ByteData counter, Uint8List aad, Uint8List data) {
    _hashHigh = _hashLow = 0;
    _hash(aad);
    _hash(data);
    _hashHigh ^= aad.length * 8;
    _hashLow ^= data.length * 8;
    _multiply();
    final mask = ByteData(16);
    counter.setUint32(12, 1);
    _aes.encryptBlock(counter, mask);
    final tag = ByteData(16)
      ..setUint64(0, mask.getUint64(0) ^ _hashHigh)
      ..setUint64(8, mask.getUint64(8) ^ _hashLow);
    return tag.buffer.asUint8List();
  }

  ByteData _counter(Uint8List nonce) {
    if (nonce.length != nonceLength) throw ArgumentError('nonce');
    return ByteData(16)..buffer.asUint8List().setRange(0, 12, nonce);
  }

  @override
  Uint8List seal(Uint8List nonce, Uint8List aad, Uint8List data) {
    final counter = _counter(nonce);
    _aes.counterMode(counter, 2, data);
    return _tag(counter, aad, data);
  }

  @override
  bool open(Uint8List nonce, Uint8List aad, Uint8List data, Uint8List tag) {
    final counter = _counter(nonce);
    if (!AesAead._same(_tag(counter, aad, data), tag)) return false;
    _aes.counterMode(counter, 2, data);
    return true;
  }
}

/// With an 11-byte nonce and a 16-byte tag, as SMB3 uses it.
class AesCcm extends AesAead {
  AesCcm(super.key);

  @override
  int get nonceLength => 11;

  Uint8List _tag(Uint8List nonce, Uint8List aad, Uint8List data) {
    if (aad.isEmpty || aad.length >= 0xFF00) throw ArgumentError('aad');
    final mac = ByteData(16);
    final bytes = mac.buffer.asUint8List();
    bytes[0] = 0x40 | ((AesAead.tagLength - 2) ~/ 2) << 3 | 3;
    bytes.setRange(1, 12, nonce);
    mac.setUint32(12, data.length);
    _aes.encryptBlock(mac, mac);

    final head = Uint8List((2 + aad.length + 15) & ~15);
    ByteData.sublistView(head).setUint16(0, aad.length);
    head.setRange(2, 2 + aad.length, aad);
    _aes.chain(mac, head);
    final whole = data.length & ~15;
    _aes.chain(mac, Uint8List.sublistView(data, 0, whole));
    if (whole < data.length) {
      _aes.chain(
          mac, Uint8List(16)..setRange(0, data.length - whole, data, whole));
    }
    final mask = _counter(nonce);
    _aes.encryptBlock(mask, mask);
    final tag = ByteData(16)
      ..setUint64(0, mask.getUint64(0) ^ mac.getUint64(0))
      ..setUint64(8, mask.getUint64(8) ^ mac.getUint64(8));
    return tag.buffer.asUint8List();
  }

  ByteData _counter(Uint8List nonce) {
    if (nonce.length != nonceLength) throw ArgumentError('nonce');
    final counter = ByteData(16)..setUint8(0, 3);
    counter.buffer.asUint8List().setRange(1, 12, nonce);
    return counter;
  }

  @override
  Uint8List seal(Uint8List nonce, Uint8List aad, Uint8List data) {
    final counter = _counter(nonce);
    final tag = _tag(nonce, aad, data);
    _aes.counterMode(counter, 1, data);
    return tag;
  }

  @override
  bool open(Uint8List nonce, Uint8List aad, Uint8List data, Uint8List tag) {
    _aes.counterMode(_counter(nonce), 1, data);
    if (AesAead._same(_tag(nonce, aad, data), tag)) return true;
    data.fillRange(0, data.length, 0);
    return false;
  }
}

/// The forward direction of AES, which is all that GCM and CCM need.
class _Aes {
  _Aes(Uint8List key) : _rounds = key.length ~/ 4 + 6 {
    if (key.length != 16 && key.length != 32) throw ArgumentError('key');
    final words = key.length ~/ 4;
    final source = ByteData.sublistView(key);
    _keys = Uint32List(4 * (_rounds + 1));
    for (var i = 0; i < words; i++) {
      _keys[i] = source.getUint32(4 * i);
    }
    var constant = 1;
    for (var i = words; i < _keys.length; i++) {
      var word = _keys[i - 1];
      if (i % words == 0) {
        word = _substitute((word << 8 | word >>> 24) & 0xFFFFFFFF) ^
            constant << 24;
        constant = constant << 1 ^ (constant & 0x80 != 0 ? 0x11B : 0);
      } else if (words > 6 && i % words == 4) {
        word = _substitute(word);
      }
      _keys[i] = _keys[i - words] ^ word;
    }
  }

  final int _rounds;
  late final Uint32List _keys;

  static final _box = _buildBox();
  static final _tables = _buildTables();
  final _t0 = _tables[0], _t1 = _tables[1], _t2 = _tables[2], _t3 = _tables[3];

  static Uint8List _buildBox() {
    final box = Uint8List(256);
    var p = 1, q = 1;
    do {
      p = (p ^ (p << 1) ^ (p & 0x80 != 0 ? 0x1B : 0)) & 0xFF;
      q ^= q << 1;
      q ^= q << 2;
      q ^= q << 4;
      q &= 0xFF;
      if (q & 0x80 != 0) q ^= 0x09;
      int turn(int n) => (q << n | q >>> (8 - n)) & 0xFF;
      box[p] = q ^ turn(1) ^ turn(2) ^ turn(3) ^ turn(4) ^ 0x63;
    } while (p != 1);
    box[0] = 0x63;
    return box;
  }

  static List<Uint32List> _buildTables() {
    final tables = List.generate(4, (_) => Uint32List(256));
    for (var i = 0; i < 256; i++) {
      final s = _box[i];
      final s2 = (s << 1 ^ (s & 0x80 != 0 ? 0x1B : 0)) & 0xFF;
      var word = s2 << 24 | s << 16 | s << 8 | (s2 ^ s);
      for (final table in tables) {
        table[i] = word;
        word = (word >>> 8 | word << 24) & 0xFFFFFFFF;
      }
    }
    return tables;
  }

  static int _substitute(int w) =>
      _box[w >>> 24] << 24 |
      _box[w >>> 16 & 0xFF] << 16 |
      _box[w >>> 8 & 0xFF] << 8 |
      _box[w & 0xFF];

  // The result of the last [_encrypt].
  int _o0 = 0, _o1 = 0, _o2 = 0, _o3 = 0;

  void _encrypt(int a, int b, int c, int d) {
    final keys = _keys, t0 = _t0, t1 = _t1, t2 = _t2, t3 = _t3, box = _box;
    a ^= keys[0];
    b ^= keys[1];
    c ^= keys[2];
    d ^= keys[3];
    final last = 4 * _rounds;
    var k = 4;
    for (; k < last; k += 4) {
      final e = t0[a >>> 24] ^
          t1[b >>> 16 & 0xFF] ^
          t2[c >>> 8 & 0xFF] ^
          t3[d & 0xFF] ^
          keys[k];
      final f = t0[b >>> 24] ^
          t1[c >>> 16 & 0xFF] ^
          t2[d >>> 8 & 0xFF] ^
          t3[a & 0xFF] ^
          keys[k + 1];
      final g = t0[c >>> 24] ^
          t1[d >>> 16 & 0xFF] ^
          t2[a >>> 8 & 0xFF] ^
          t3[b & 0xFF] ^
          keys[k + 2];
      d = t0[d >>> 24] ^
          t1[a >>> 16 & 0xFF] ^
          t2[b >>> 8 & 0xFF] ^
          t3[c & 0xFF] ^
          keys[k + 3];
      a = e;
      b = f;
      c = g;
    }
    int end(int w, int x, int y, int z) =>
        box[w >>> 24] << 24 |
        box[x >>> 16 & 0xFF] << 16 |
        box[y >>> 8 & 0xFF] << 8 |
        box[z & 0xFF];
    _o0 = end(a, b, c, d) ^ keys[k];
    _o1 = end(b, c, d, a) ^ keys[k + 1];
    _o2 = end(c, d, a, b) ^ keys[k + 2];
    _o3 = end(d, a, b, c) ^ keys[k + 3];
  }

  void encryptBlock(ByteData from, ByteData to) {
    _encrypt(from.getUint32(0), from.getUint32(4), from.getUint32(8),
        from.getUint32(12));
    to
      ..setUint32(0, _o0)
      ..setUint32(4, _o1)
      ..setUint32(8, _o2)
      ..setUint32(12, _o3);
  }

  /// Applies the key stream that starts at [first] in the last four bytes of
  /// [counter] to [data].
  void counterMode(ByteData counter, int first, Uint8List data) {
    final a = counter.getUint32(0),
        b = counter.getUint32(4),
        c = counter.getUint32(8);
    final view = ByteData.sublistView(data);
    final whole = data.length & ~15;
    var n = first;
    for (var i = 0; i < whole; i += 16) {
      _encrypt(a, b, c, n++);
      view
        ..setUint32(i, view.getUint32(i) ^ _o0)
        ..setUint32(i + 4, view.getUint32(i + 4) ^ _o1)
        ..setUint32(i + 8, view.getUint32(i + 8) ^ _o2)
        ..setUint32(i + 12, view.getUint32(i + 12) ^ _o3);
    }
    if (whole < data.length) {
      final stream = ByteData(16);
      _encrypt(a, b, c, n);
      stream
        ..setUint32(0, _o0)
        ..setUint32(4, _o1)
        ..setUint32(8, _o2)
        ..setUint32(12, _o3);
      for (var i = whole; i < data.length; i++) {
        data[i] ^= stream.getUint8(i - whole);
      }
    }
  }

  /// CBC-MAC over whole blocks.
  void chain(ByteData mac, Uint8List data) {
    final view = ByteData.sublistView(data);
    var a = mac.getUint32(0),
        b = mac.getUint32(4),
        c = mac.getUint32(8),
        d = mac.getUint32(12);
    for (var i = 0; i < data.length; i += 16) {
      _encrypt(a ^ view.getUint32(i), b ^ view.getUint32(i + 4),
          c ^ view.getUint32(i + 8), d ^ view.getUint32(i + 12));
      a = _o0;
      b = _o1;
      c = _o2;
      d = _o3;
    }
    mac
      ..setUint32(0, a)
      ..setUint32(4, b)
      ..setUint32(8, c)
      ..setUint32(12, d);
  }
}
