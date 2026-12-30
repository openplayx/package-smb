import 'package:smb_connect/src/exceptions.dart';
import 'package:smb_connect/src/smb/nt_status.dart';
import 'package:test/test.dart';

void main() {
  test('SmbException.code preserves NT statusCode and human-readable message', () {
    final err = SmbException.code(NtStatus.NT_STATUS_ACCESS_DENIED);
    expect(err.statusCode, NtStatus.NT_STATUS_ACCESS_DENIED);
    expect(err.message, 'Access is denied.');
    expect(err.toString(), 'SmbException(Access is denied.)');
  });

  test('SmbException.code maps NT_STATUS_LOGON_FAILURE', () {
    final err = SmbException.code(NtStatus.NT_STATUS_LOGON_FAILURE);
    expect(err.statusCode, NtStatus.NT_STATUS_LOGON_FAILURE);
    expect(err.message, isNotEmpty);
  });
}
