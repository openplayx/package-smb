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

  /// READs kept in flight ahead of the reader, on top of the one being
  /// consumed. The first small read stays alone so a metadata probe costs one
  /// request; a sustained sequential read keeps several MiB in flight, so a
  /// high-latency path (e.g. a remote Relay, ~200 ms) is limited by bandwidth
  /// instead of by one request per round trip.
  static const mediumDepth = 1;
  static const largeDepth = 4;
  int get pipelineDepth => _sequentialBytes < small
      ? 0
      : _sequentialBytes < warmBytes
          ? mediumDepth
          : largeDepth;

  void recordRead(int bytes) {
    RangeError.checkNotNegative(bytes, 'bytes');
    _sequentialBytes = min(warmBytes, _sequentialBytes + bytes);
  }

  void reset() => _sequentialBytes = 0;
  SmbReadRamp clone() => SmbReadRamp(sequentialBytes: _sequentialBytes);
}
