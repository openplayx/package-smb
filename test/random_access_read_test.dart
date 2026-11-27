import 'dart:async';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:smb_connect/src/configuration.dart';
import 'package:smb_connect/src/connect/impl/base_configuration.dart';
import 'package:smb_connect/src/connect/smb_file.dart';
import 'package:smb_connect/src/connect/smb_random_access_file.dart';
import 'package:smb_connect/src/connect/smb_read_ramp.dart';
import 'package:smb_connect/src/connect/smb_tree.dart';
import 'package:smb_connect/src/smb/ntlm_password_authenticator.dart';
import 'package:test/test.dart';

class TestTree implements SmbTree {
  @override
  final Configuration config;
  TestTree({int bufferSize = 4096})
      : config = BaseConfiguration(
            credentials: NtlmPasswordAuthenticator(),
            username: '',
            password: '',
            domain: '',
            readBufferSize: bufferSize);
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class MemoryController extends SmbRandomAccessFileController {
  final Uint8List data;
  int chunkSize;
  int reads = 0, closes = 0;
  final List<int> requested = [];
  Completer<void>? openGate, readGate;
  MemoryController(this.data,
      {this.chunkSize = 4096, int? declaredSize, int bufferSize = 4096})
      : super(
            SmbFile('/share/test', '/test', 'share', 0, 0, 0, 0,
                declaredSize ?? data.length, true),
            TestTree(bufferSize: bufferSize),
            FileMode.read);
  @override
  Future<int?> open() async {
    await openGate?.future;
    return file.size;
  }

  @override
  Future<void> close() async {
    closes++;
  }

  @override
  Future<int> read(Uint8List buff, int offset, int length) async {
    reads++;
    requested.add(length);
    await readGate?.future;
    final count = min(min(length, chunkSize), data.length - offset);
    if (count <= 0) return 0;
    buff.setRange(0, count, data, offset);
    return count;
  }

  @override
  Future<int> write(List<int> buff, int offset, int start, int length) =>
      throw UnimplementedError();
}

void main() {
  test('progressive requests ramp after consumed bytes and preserve file data',
      () async {
    final data =
        Uint8List.fromList(List.generate(2 * 1024 * 1024, (i) => i % 251));
    final c = MemoryController(data,
        bufferSize: SmbReadRamp.large, chunkSize: SmbReadRamp.large);
    final ramp = SmbReadRamp();
    final f = SmbRandomAccessFile(c.file, c, 0, ramp);
    var offset = 0;
    for (final size in [
      SmbReadRamp.small,
      SmbReadRamp.medium,
      SmbReadRamp.large
    ]) {
      expect(await f.read(size), data.sublist(offset, offset + size));
      offset += size;
    }
    expect(c.requested,
        [SmbReadRamp.small, SmbReadRamp.medium, SmbReadRamp.large]);
    await f.close();
  });
  test(
      'warm seed survives initial position, cached seeks; new uncached seek resets',
      () async {
    final data = Uint8List(4 * 1024 * 1024);
    final c = MemoryController(data,
        bufferSize: SmbReadRamp.large, chunkSize: SmbReadRamp.large);
    final ramp = SmbReadRamp(sequentialBytes: SmbReadRamp.warmBytes);
    final f = SmbRandomAccessFile(c.file, c, 0, ramp);
    await f.setPosition(1024 * 1024);
    await f.read(1);
    expect(c.requested, [SmbReadRamp.large]);
    await f.setPosition(1024 * 1024 + 80);
    await f.read(1);
    expect(c.requested.length, 1);
    expect(ramp.readSize, SmbReadRamp.large);
    await f.setPosition(3 * 1024 * 1024);
    await f.read(1);
    expect(c.requested.last, SmbReadRamp.small);
    await f.close();
  });
  test(
      'partial server replies warm only after actual bytes; configured cap holds',
      () async {
    final c = MemoryController(Uint8List(1024 * 1024),
        bufferSize: 32768, chunkSize: 16384);
    final ramp = SmbReadRamp();
    final f = SmbRandomAccessFile(c.file, c, 0, ramp);
    await f.read(32768);
    expect(ramp.readSize, SmbReadRamp.small);
    await f.read(32768);
    expect(ramp.readSize, SmbReadRamp.medium);
    expect(c.requested, everyElement(lessThanOrEqualTo(32768)));
    await f.close();
  });
  final data = Uint8List.fromList(List.generate(10003, (i) => (i * 37) % 251));
  test('short reads, bounded readInto, and partial EOF contain exact data',
      () async {
    final c = MemoryController(data, chunkSize: 37);
    final f = SmbRandomAccessFile(c.file, c);
    final output = Uint8List(151)..fillRange(0, 151, 255);
    expect(await f.readInto(output, 7, 119), 112);
    expect(output.sublist(7, 119), data.sublist(0, 112));
    expect(output.sublist(119), everyElement(255));
    expect(await f.read(data.length), data.sublist(112));
    expect(await f.read(1), isEmpty);
    expect(await f.readByte(), -1);
    expect(await f.position(), data.length);
    await f.close();
  });
  test('seek backward inside buffer and forward outside buffer preserves bytes',
      () async {
    final c = MemoryController(data);
    final f = SmbRandomAccessFile(c.file, c);
    expect(await f.read(23), data.sublist(0, 23));
    await f.setPosition(5);
    expect(await f.read(101), data.sublist(5, 106));
    await f.setPosition(8001);
    expect(await f.read(5000), data.sublist(8001));
    await f.setPosition(data.length + 100);
    expect(await f.read(8), isEmpty);
    await f.close();
  });
  test(
      'server EOF before advertised length stops without zero padding or looping',
      () async {
    final c = MemoryController(data, declaredSize: 20000);
    final f = SmbRandomAccessFile(c.file, c);
    expect(await f.read(20000), data);
    expect(c.reads, lessThan(6));
    await f.close();
  });
  test('seek within cached data aligns both forward and backward read cursors',
      () async {
    final c = MemoryController(data);
    final f = SmbRandomAccessFile(c.file, c);
    expect(await f.read(100), data.sublist(0, 100));
    await f.setPosition(500);
    expect(await f.read(300), data.sublist(500, 800));
    await f.setPosition(17);
    expect(await f.read(91), data.sublist(17, 108));
    expect(c.reads, 1);
    await f.close();
  });
  test('close before open is idempotent and prevents later operations',
      () async {
    final c = MemoryController(data);
    final f = SmbRandomAccessFile(c.file, c);
    await f.close();
    await f.close();
    expect(c.closes, 0);
    await expectLater(f.read(1), throwsA(isA<FileSystemException>()));
  });
  test('close during open waits for handle then releases it once', () async {
    final c = MemoryController(data)..openGate = Completer<void>();
    final f = SmbRandomAccessFile(c.file, c);
    final pending = expectLater(f.read(1), throwsA(isA<FileSystemException>()));
    await Future<void>.delayed(Duration.zero);
    final closing = f.close();
    c.openGate!.complete();
    await closing;
    await pending;
    await f.close();
    expect(c.closes, 1);
  });
  test(
      'close during blocked read releases handle and prevents returning stale data',
      () async {
    final c = MemoryController(data)..readGate = Completer<void>();
    final f = SmbRandomAccessFile(c.file, c);
    final pending = expectLater(f.read(1), throwsA(isA<FileSystemException>()));
    await Future<void>.delayed(Duration.zero);
    await f.close();
    c.readGate!.complete();
    await pending;
    expect(c.closes, 1);
  });
  test('invalid offsets and read ranges are rejected', () async {
    final c = MemoryController(data);
    final f = SmbRandomAccessFile(c.file, c);
    await expectLater(f.setPosition(-1), throwsRangeError);
    await expectLater(f.read(-1), throwsRangeError);
    await expectLater(f.readInto(Uint8List(4), 1, 5), throwsRangeError);
    await f.close();
  });
}
