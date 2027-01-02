import 'dart:async';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:smb_connect/src/connect/smb_file.dart';
import 'package:smb_connect/src/connect/smb_random_access_file.dart';
import 'package:smb_connect/src/connect/smb_read_ramp.dart';
import 'package:smb_connect/src/utils/socket/socket_reader.dart';
import 'package:smb_connect/src/utils/socket/socket_writer.dart';
import 'package:test/test.dart';

import 'random_access_read_test.dart' show TestTree;

/// A server with a round-trip delay that answers concurrent READs, like an
/// SMB2 connection with several requests in flight.
class LatencyController extends SmbRandomAccessFileController {
  final Uint8List data;
  final Duration rtt;
  int inFlight = 0, maxInFlight = 0;
  final List<int> offsets = [];
  final Set<int> failAt = {};
  LatencyController(this.data, {this.rtt = const Duration(milliseconds: 20)})
      : super(
            SmbFile(
                '/share/test', '/test', 'share', 0, 0, 0, 0, data.length, true),
            TestTree(bufferSize: SmbReadRamp.large),
            FileMode.read);

  @override
  bool get supportsConcurrentReads => true;

  @override
  Future<int?> open() async {
    await Future<void>.delayed(rtt);
    return file.size;
  }

  @override
  Future<void> close() async {}

  @override
  Future<int> read(Uint8List buff, int offset, int length) async {
    offsets.add(offset);
    inFlight++;
    maxInFlight = max(maxInFlight, inFlight);
    try {
      await Future<void>.delayed(rtt);
      if (failAt.contains(offset)) throw const SocketException('read failed');
      final count = min(length, data.length - offset);
      if (count <= 0) return 0;
      buff.setRange(0, count, data, offset);
      return count;
    } finally {
      inFlight--;
    }
  }

  @override
  Future<int> write(List<int> buff, int offset, int start, int length) =>
      throw UnimplementedError();
}

Uint8List pattern(int n) =>
    Uint8List.fromList(List.generate(n, (i) => (i * 31 + 7) % 253));

void main() {
  test('sequential reads keep several READs in flight and return exact bytes',
      () async {
    final data = pattern(12 * 1024 * 1024 + 12345);
    final c = LatencyController(data);
    final f = SmbRandomAccessFile(c.file, c, 0, SmbReadRamp());
    final out = BytesBuilder(copy: false);
    while (true) {
      final chunk = await f.read(256 * 1024);
      if (chunk.isEmpty) break;
      out.add(chunk);
    }
    expect(out.toBytes(), data);
    // The first probe READ is alone; a warm stream has 1 + largeDepth.
    expect(c.offsets.first, 0);
    expect(c.maxInFlight, SmbReadRamp.largeDepth);
    await f.close();
  });

  test('pipelining cuts the time of a warm stream on a high-latency path',
      () async {
    final data = pattern(64 * 1024 * 1024);
    Future<Duration> timeRead(bool concurrent) async {
      final c = _Toggle(data, concurrent);
      final f = SmbRandomAccessFile(c.file, c, 0, SmbReadRamp());
      final watch = Stopwatch()..start();
      while ((await f.read(1024 * 1024)).isNotEmpty) {}
      await f.close();
      return watch.elapsed;
    }

    final serial = await timeRead(false);
    final pipelined = await timeRead(true);
    expect(pipelined * 3, lessThan(serial),
        reason: 'serial $serial vs pipelined $pipelined');
  });

  test('a seek drops READs issued for the old position and restarts small',
      () async {
    final data = pattern(16 * 1024 * 1024);
    final c = LatencyController(data);
    final f = SmbRandomAccessFile(c.file, c, 0, SmbReadRamp());
    for (var i = 0; i < 6; i++) {
      await f.read(512 * 1024);
    }
    final target = 10 * 1024 * 1024 + 99;
    await f.setPosition(target);
    final chunk = await f.read(4096);
    expect(chunk, data.sublist(target, target + 4096));
    // The READ after the seek is a fresh small probe at the new offset.
    expect(c.offsets.where((o) => o == target), hasLength(1));
    await f.close();
  });

  test('a failing READ that was dropped is not reported; a consumed one is',
      () async {
    final data = pattern(16 * 1024 * 1024);
    final c = LatencyController(data);
    final errors = <Object>[];
    await runZonedGuarded(() async {
      final f = SmbRandomAccessFile(c.file, c, 0, SmbReadRamp());
      for (var i = 0; i < 4; i++) {
        await f.read(256 * 1024);
      }
      // Fail everything queued ahead, then seek away from it.
      c.failAt.addAll(List.generate(64, (i) => i * 64 * 1024));
      c.failAt.addAll(List.generate(16, (i) => 1024 * 1024 + i * 1024 * 1024));
      await f.setPosition(15 * 1024 * 1024);
      c.failAt.clear();
      expect(await f.read(10),
          data.sublist(15 * 1024 * 1024, 15 * 1024 * 1024 + 10));
      await Future<void>.delayed(const Duration(milliseconds: 100));
      await f.close();

      final g = SmbRandomAccessFile(c.file, c, 0, SmbReadRamp());
      await g.read(64 * 1024);
      await g.read(256 * 1024);
      c.failAt.add(64 * 1024 + 256 * 1024);
      await expectLater(g.read(256 * 1024), throwsA(isA<SocketException>()));
      await g.close();
    }, (e, _) => errors.add(e));
    await Future<void>.delayed(const Duration(milliseconds: 100));
    expect(errors, isEmpty);
  });

  test('writes made while a flush is in progress are sent in order', () async {
    final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(server.close);
    final received = BytesBuilder();
    final done = Completer<void>();
    server.listen((peer) => peer.listen(received.add, onDone: done.complete));
    final socket = await Socket.connect(server.address, server.port);
    final writer = SocketWriter(socket);
    final flushes = <Future<void>>[];
    for (var i = 0; i < 50; i++) {
      final frame = Uint8List(70000)..fillRange(0, 70000, i);
      writer.write(frame, 0, frame.length);
      flushes.add(writer.flush());
    }
    await Future.wait(flushes);
    await socket.close();
    await done.future;
    final bytes = received.toBytes();
    expect(bytes.length, 50 * 70000);
    for (var i = 0; i < 50; i++) {
      expect(bytes[i * 70000], i);
      expect(bytes[i * 70000 + 69999], i);
    }
  });

  test('the reader waits while bytes trickle in and fails only on a stall',
      () async {
    final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(server.close);
    late Socket peer;
    final accepted = Completer<void>();
    server.listen((p) {
      peer = p;
      accepted.complete();
    });
    final socket = await Socket.connect(server.address, server.port);
    addTearDown(socket.destroy);
    await accepted.future;
    final reader = SocketReader2(socket, () {},
        stallTimeout: const Duration(milliseconds: 300));
    // 10 chunks 100 ms apart: 1 s in total, longer than the stall timeout.
    unawaited(() async {
      for (var i = 0; i < 10; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 100));
        peer.add(Uint8List(1000)..fillRange(0, 1000, i));
      }
    }());
    final buffer = Uint8List(10000);
    expect(await reader.read(buffer, 0, 10000), 10000);
    expect(buffer[9999], 9);
    // Nothing more arrives: the next read fails after the stall timeout.
    final watch = Stopwatch()..start();
    await expectLater(reader.read(buffer, 0, 1), throwsA(anything));
    expect(watch.elapsedMilliseconds, greaterThanOrEqualTo(250));
    peer.destroy();
  });

  test('zero-length read and skip return 0 without touching empty chunks',
      () async {
    final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(server.close);
    final accepted = Completer<Socket>();
    server.listen(accepted.complete);
    final socket = await Socket.connect(server.address, server.port);
    addTearDown(socket.destroy);
    final peer = await accepted.future;
    addTearDown(peer.destroy);
    final reader = SocketReader2(socket, () {});
    expect(await reader.read(Uint8List(4), 0, 0), 0);
    expect(await reader.skip(0), 0);
    await reader.close();
  });
}

class _Toggle extends LatencyController {
  final bool concurrent;
  _Toggle(Uint8List data, this.concurrent)
      : super(data, rtt: const Duration(milliseconds: 40));
  @override
  bool get supportsConcurrentReads => concurrent;
}
