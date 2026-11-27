import 'package:smb_connect/smb_connect.dart';
import 'package:test/test.dart';

void main() {
  test('only consumed bytes advance the bounded ramp', () {
    final r = SmbReadRamp();
    r.recordRead(0);
    expect(r.readSize, SmbReadRamp.small);
    r.recordRead(SmbReadRamp.small - 1);
    expect(r.readSize, SmbReadRamp.small);
    r.recordRead(1);
    expect(r.readSize, SmbReadRamp.medium);
    r.recordRead(SmbReadRamp.medium);
    expect(r.readSize, SmbReadRamp.large);
    r.recordRead(100000000);
    expect(r.sequentialBytes, SmbReadRamp.warmBytes);
  });
  test('cloned ranges have independent progress and reset', () {
    final r = SmbReadRamp()..recordRead(SmbReadRamp.small);
    final next = r.clone();
    next.recordRead(SmbReadRamp.medium);
    expect(r.readSize, SmbReadRamp.medium);
    expect(next.readSize, SmbReadRamp.large);
    next.reset();
    expect(next.readSize, SmbReadRamp.small);
    expect(r.readSize, SmbReadRamp.medium);
  });
  test('invalid byte counters are rejected', () {
    expect(() => SmbReadRamp(sequentialBytes: -1), throwsRangeError);
    expect(() => SmbReadRamp().recordRead(-1), throwsRangeError);
  });
}
