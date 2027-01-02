// How much is requested ahead on connections of different speed (OPENP-477).
import 'dart:async';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:smb_connect/src/connect/smb_file.dart';
import 'package:smb_connect/src/connect/smb_random_access_file.dart';
import 'package:smb_connect/src/connect/smb_read_ramp.dart';
import 'package:test/test.dart';

import 'random_access_read_test.dart' show TestTree;

/// A connection that delivers one answer after the other, in the order of the
/// requests, whether or not anybody still wants them.
class _Line {
  _Line({required this.bytesPerSecond, required this.rtt});
  final int bytesPerSecond;
  final Duration rtt;
  final _clock = Stopwatch()..start();
  Duration _free = Duration.zero;

  Future<void> deliver(int bytes) {
    final now = _clock.elapsed;
    final start = now + rtt > _free ? now + rtt : _free;
    _free = start + Duration(microseconds: bytes * 1000000 ~/ bytesPerSecond);
    return Future<void>.delayed(_free - now);
  }
}

class _Remote extends SmbRandomAccessFileController {
  _Remote(this.line)
      : super(
            SmbFile('/share/film', '/film', 'share', 0, 0, 0, 0, 1 << 30, true),
            TestTree(bufferSize: SmbReadRamp.large),
            FileMode.read);
  final _Line line;
  @override
  bool get supportsConcurrentReads => true;
  @override
  Future<int?> open() async {
    await line.deliver(0);
    return file.size;
  }

  @override
  Future<void> close() async {}
  @override
  Future<int> read(Uint8List buff, int offset, int length) async {
    final count = min(length, file.size - offset);
    await line.deliver(count);
    return count;
  }

  @override
  Future<int> write(List<int> buff, int offset, int start, int length) =>
      throw UnimplementedError();
}

/// Asks for as much as before the limit.
class _Unlimited extends SmbReadRamp {
  @override
  void recordTransfer(int bytes, Duration elapsed,
      {Duration roundTrip = Duration.zero}) {}
}

const _kb = 1024;

/// Bytes per second while reading on for [time], not counting the [start].
Future<double> _speed(_Remote remote, SmbReadRamp ramp, Duration time,
    {Duration start = Duration.zero}) async {
  final file = SmbRandomAccessFile(remote.file, remote, 0, ramp);
  final clock = Stopwatch()..start();
  Future<int> readUntil(Duration end) async {
    var bytes = 0;
    while (clock.elapsed < end) {
      bytes += (await file.read(256 * _kb)).length;
    }
    return bytes;
  }

  await readUntil(start);
  final from = clock.elapsedMicroseconds;
  final bytes = await readUntil(start + time);
  final speed = bytes * 1e6 / (clock.elapsedMicroseconds - from);
  await file.close();
  return speed;
}

void main() {
  // Each on a connection of its own, all at the same time.
  test('a jump is answered soon', () async {
    Future<String?> jump(int speed, int rtt, int after) async {
      final remote = _Remote(
          _Line(bytesPerSecond: speed, rtt: Duration(milliseconds: rtt)));
      await _speed(remote, SmbReadRamp(), Duration(seconds: after));
      final wait = Stopwatch()..start();
      // The player asks for the new position with a request of its own.
      final file =
          SmbRandomAccessFile(remote.file, remote, 500 << 20, SmbReadRamp());
      await file.read(64 * _kb);
      await file.close();
      return wait.elapsedMilliseconds < 2000
          ? null
          : '${speed ~/ _kb} KB/s, $rtt ms, after $after s: ${wait.elapsed}';
    }

    final late = await Future.wait([
      for (final speed in [200, 400, 1600, 20000])
        for (final rtt in [5, 200])
          for (final after in [1, 2, 4, 6]) jump(speed * _kb, rtt, after),
    ]);
    expect(late.nonNulls, isEmpty);
  });

  test('reading on is as fast as without a limit', () async {
    Future<String?> compare(int speed, int rtt) async {
      Future<double> measure(SmbReadRamp ramp) => _speed(
          _Remote(
              _Line(bytesPerSecond: speed, rtt: Duration(milliseconds: rtt))),
          ramp,
          const Duration(seconds: 7),
          // A distant connection takes a few round trips to get going.
          start: const Duration(seconds: 3));
      final [limited, unlimited] =
          await Future.wait([measure(SmbReadRamp()), measure(_Unlimited())]);
      final text = '${speed ~/ _kb} KB/s, $rtt ms: ${limited ~/ _kb} KB/s, '
          'without a limit ${unlimited ~/ _kb} KB/s';
      printOnFailure(text);
      return limited > unlimited * .9 ? null : text;
    }

    final slower = await Future.wait([
      for (final (speed, rtt) in [
        (20 << 20, 5),
        (20 << 20, 60),
        (20 << 20, 200),
        (8 << 20, 400),
        (4 << 20, 200),
        (1600 * _kb, 200),
        (400 * _kb, 200),
        (400 * _kb, 5),
        (200 * _kb, 200),
      ])
        compare(speed, rtt),
    ]);
    expect(slower.nonNulls, isEmpty);
  });

  test('the ramp keeps its knowledge for the request that goes on', () {
    final ramp = SmbReadRamp(sequentialBytes: SmbReadRamp.warmBytes);
    expect(ramp.readSize, SmbReadRamp.large);
    expect(ramp.allowsAhead(4 * SmbReadRamp.large, SmbReadRamp.large), isTrue);
    ramp.recordTransfer(512 * _kb, const Duration(seconds: 1));
    final next = ramp.clone();
    expect(next.readSize, SmbReadRamp.medium);
    expect(next.allowsAhead(SmbReadRamp.medium, SmbReadRamp.medium), isTrue);
    expect(
        next.allowsAhead(2 * SmbReadRamp.medium, SmbReadRamp.medium), isFalse);
    // A connection that gets faster is used within a few transfers.
    for (var i = 0; i < 4; i++) {
      next.recordTransfer(SmbReadRamp.large, const Duration(milliseconds: 200));
    }
    expect(next.readSize, SmbReadRamp.large);
    expect(ramp.readSize, SmbReadRamp.medium);
    // A prompt answer to a small request does not count against it.
    next.recordTransfer(SmbReadRamp.small, const Duration(milliseconds: 200));
    expect(next.readSize, SmbReadRamp.large);
    // Nor does one that was mostly the round trip.
    next.recordTransfer(SmbReadRamp.small, const Duration(milliseconds: 200),
        roundTrip: const Duration(milliseconds: 190));
    expect(next.readSize, SmbReadRamp.large);
    // One that took too long does.
    next.recordTransfer(1536 * _kb, const Duration(seconds: 3));
    expect(next.readSize, SmbReadRamp.medium);
  });
}
