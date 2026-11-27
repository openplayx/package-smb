import 'dart:math';

/// Opt-in, bounded progression for one sequential read flow. Sharing a ramp
/// between concurrent file handles is not supported; clone for each flow.
class SmbReadRamp {
  static const small = 64 * 1024;
  static const medium = 256 * 1024;
  static const large = 1024 * 1024;
  static const warmBytes = small + medium;

  int _sequentialBytes;
  SmbReadRamp({int sequentialBytes = 0})
      : _sequentialBytes = min(warmBytes,
            RangeError.checkNotNegative(sequentialBytes, 'sequentialBytes'));

  int get sequentialBytes => _sequentialBytes;
  int get readSize => _sequentialBytes < small
      ? small
      : _sequentialBytes < warmBytes
          ? medium
          : large;

  void recordRead(int bytes) {
    RangeError.checkNotNegative(bytes, 'bytes');
    _sequentialBytes = min(warmBytes, _sequentialBytes + bytes);
  }

  void reset() => _sequentialBytes = 0;
  SmbReadRamp clone() => SmbReadRamp(sequentialBytes: _sequentialBytes);
}
