import 'package:smb_connect/src/connect/impl/smb1/com/smb_com_read_and_x.dart';
import 'package:smb_connect/src/connect/impl/smb1/com/smb_com_read_and_x_response.dart';
import 'package:smb_connect/src/exceptions.dart';
import 'package:smb_connect/src/smb/nt_status.dart';
import 'dart:typed_data';

import 'package:smb_connect/src/connect/dcerpc.dart';
import 'package:smb_connect/src/connect/impl/smb1/trans/trans_transact_named_pipe.dart';
import 'package:smb_connect/src/connect/impl/smb1/trans/trans_transact_named_pipe_response.dart';
import 'package:smb_connect/src/smb/request_param.dart';

class DcerpcSmb1 extends DcerpcBase {
  final int fid;

  DcerpcSmb1(super.transport, super.tree, this.fid);

  static const _maxData = 1024;

  @override
  Future<Uint8List> transact(Uint8List buf, int offset, int length) async {
    final output = Uint8List(DcerpcBase.maxRecv);
    final request =
        TransTransactNamedPipe(transport.config, fid, buf, offset, length);
    final response = TransTransactNamedPipeResponse(transport.config, output);
    request.setMaxDataCount(_maxData);
    tree.prepare(request);
    await transport
        .sendrecvComTransaction(request, response, {RequestParam.NO_RETRY});
    _check(response.errorCode);
    return Uint8List.sublistView(output, 0, response.getResponseLength());
  }

  @override
  Future<Uint8List> readMore() async {
    final output = Uint8List(_maxData);
    final request = SmbComReadAndX(transport.config, fid, 0, _maxData)
      ..setOpenTimeout(0);
    final response = SmbComReadAndXResponse(transport.config, output);
    tree.prepare(request);
    await transport
        .sendrecv(request, response: response, params: {RequestParam.NO_RETRY});
    _check(response.errorCode);
    return Uint8List.sublistView(output, 0, response.getDataLength());
  }

  // An overflow only means that more follows.
  void _check(int status) {
    if (status != NtStatus.NT_STATUS_OK &&
        status != NtStatus.NT_STATUS_BUFFER_OVERFLOW) {
      throw SmbServerException(
          SmbServerProblem.shareList, SmbException.getMessageByCode(status));
    }
  }
}
