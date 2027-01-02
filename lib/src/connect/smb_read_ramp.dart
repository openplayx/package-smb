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
  int get readSize => min(_rampSize, _budget ~/ 2 ~/ small * small);
  int get _rampSize => _sequentialBytes < small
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

  /// A READ cannot be taken back: what is in flight when the reader jumps
  /// arrives before anything from the new position. So no more is requested
  /// ahead than the connection delivers in this time. It has to be longer than
  /// a round trip, or the requests in flight would limit the speed themselves.
  static const maxAhead = Duration(milliseconds: 1000);

  /// Bytes per microsecond; null while unknown.
  double? _speed;

  /// What the connection delivers in [maxAhead], in two READs or more. Never
  /// less than [medium]: so few bytes say little about a distant connection.
  int get _budget => switch (_speed) {
        null => _unlimited,
        final speed =>
          (speed * maxAhead.inMicroseconds).clamp(medium, _unlimited).toInt(),
      };
  static const _unlimited = 1 << 30;

  /// Whether a READ of [bytes] may be sent while [inFlight] bytes are still
  /// to come.
  bool allowsAhead(int inFlight, int bytes) => inFlight + bytes <= _budget;

  /// A READ was answered [elapsed] after it was sent, and [bytes] were to come
  /// at that time, its own included. [roundTrip] of it passes however few they
  /// are. Most of a prompt answer may be just that, which makes the speed
  /// uncertain: it is taken for no more than eight times what was seen, and such
  /// an answer never lowers it, only raises it. An answer that took longer than
  /// [maxAhead] shows that too much was requested, and the speed is taken from it.
  void recordTransfer(int bytes, Duration elapsed,
      {Duration roundTrip = Duration.zero}) {
    RangeError.checkNotNegative(bytes, 'bytes');
    final time = elapsed.inMicroseconds;
    final onTheLine = max(time - roundTrip.inMicroseconds, time / 8);
    final latest = bytes / max(1, onTheLine);
    final known = _speed;
    if (known == null ||
        latest > known ||
        onTheLine > maxAhead.inMicroseconds) {
      _speed = latest;
    }
  }

  void recordRead(int bytes) {
    RangeError.checkNotNegative(bytes, 'bytes');
    _sequentialBytes = min(warmBytes, _sequentialBytes + bytes);
  }

  void reset() => _sequentialBytes = 0;
  SmbReadRamp clone() =>
      SmbReadRamp(sequentialBytes: _sequentialBytes).._speed = _speed;
}
