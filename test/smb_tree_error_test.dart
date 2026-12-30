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

  test('SmbException.code maps NT_STATUS_OBJECT_NAME_NOT_FOUND and BAD_NETWORK_NAME', () {
    final notFound = SmbException.code(NtStatus.NT_STATUS_OBJECT_NAME_NOT_FOUND);
    expect(notFound.statusCode, NtStatus.NT_STATUS_OBJECT_NAME_NOT_FOUND);
    expect(notFound, isA<SmbException>());

    final badShare = SmbException.code(NtStatus.NT_STATUS_BAD_NETWORK_NAME);
    expect(badShare.statusCode, NtStatus.NT_STATUS_BAD_NETWORK_NAME);
    expect(badShare, isA<SmbException>());
  });
}
