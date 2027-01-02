import 'dart:typed_data';

import 'package:smb_connect/src/connect/dcerpc.dart';
import 'package:smb_connect/src/connect/impl/smb2/create/smb2_create_response.dart';
import 'package:smb_connect/src/connect/impl/smb2/io/smb2_read_request.dart';
import 'package:smb_connect/src/connect/impl/smb2/io/smb2_read_response.dart';
import 'package:smb_connect/src/connect/impl/smb2/ioctl/smb2_ioctl_request.dart';
import 'package:smb_connect/src/exceptions.dart';
import 'package:smb_connect/src/smb/nt_status.dart';
import 'package:smb_connect/src/connect/impl/smb2/ioctl/smb2_ioctl_response.dart';
import 'package:smb_connect/src/smb/request_param.dart';
import 'package:smb_connect/src/utils/byte_encodable.dart';

class DcerpcSmb2 extends DcerpcBase {
  final Smb2CreateResponse req;

  DcerpcSmb2(super.transport, super.tree, this.req);

  @override
  Future<Uint8List> transact(Uint8List buf, int offset, int length) async {
    final output = Uint8List(DcerpcBase.maxRecv);
    final request = Smb2IoctlRequest(
      transport.config,
      Smb2IoctlRequest.FSCTL_PIPE_TRANSCEIVE,
      fileId: req.fileId,
      outputBuffer: output,
      maxOutputResponse: DcerpcBase.maxRecv,
      flags2: Smb2IoctlRequest.SMB2_O_IOCTL_IS_FSCTL,
      inputData: ByteEncodable(buf, offset, length),
    );
    tree.prepare(request);
    final response = await transport
        .sendrecv<Smb2IoctlResponse>(request, params: {RequestParam.NO_RETRY});
    _check(response.status);
    return Uint8List.sublistView(output, 0, response.outputLength);
  }

  @override
  Future<Uint8List> readMore() async {
    final output = Uint8List(DcerpcBase.maxRecv);
    final request = Smb2ReadRequest(transport.config, req.fileId, output, 0,
        readLength: output.length);
    tree.prepare(request);
    final response = await transport
        .sendrecv<Smb2ReadResponse>(request, params: {RequestParam.NO_RETRY});
    _check(response.status);
    return Uint8List.sublistView(output, 0, response.dataLength);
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
