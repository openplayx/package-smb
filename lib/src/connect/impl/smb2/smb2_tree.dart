import 'package:smb_connect/src/connect/impl/smb2/smb2_session.dart';
import 'package:smb_connect/src/connect/impl/smb2/server_message_block2_response.dart';
import 'package:smb_connect/src/connect/smb_transport.dart';
import 'package:smb_connect/src/connect/smb_tree.dart';
import 'package:smb_connect/src/connect/common/common_server_message_block_request.dart';
import 'package:smb_connect/src/connect/impl/smb2/tree/smb2_tree_connect_request.dart';
import 'package:smb_connect/src/connect/impl/smb2/tree/smb2_tree_connect_response.dart';
import 'package:smb_connect/src/connect/impl/smb2/tree/smb2_tree_disconnect_request.dart';
import 'package:smb_connect/src/connect/common/tree_connect_response.dart';
import 'package:smb_connect/src/exceptions.dart';
import 'package:smb_connect/src/smb/nt_status.dart';

class Smb2Tree extends SmbTree {
  final Smb2Session _session;

  Smb2Tree(SmbTransport transport, this._session, String share, String? service)
      : super(transport, _session, share, service);

  @override
  Future<void> setup() async {
    await _session.setup();

    CommonServerMessageBlockRequest request;
    TreeConnectResponse? response;

    String tconHostName = session.getTargetHost();
    String unc = "\\\\$tconHostName\\$share";

    request = Smb2TreeConnectRequest(config, unc);
    session.prepareRequest(request);
    response = await transport.sendrecv(request);
    if (response is ServerMessageBlock2Response) {
      final status = (response as ServerMessageBlock2Response).status;
      if (status != NtStatus.NT_STATUS_OK) {
        throw SmbException.code(status, SmbException.getMessageByCode(status));
      }
    }
    treeId = response.getTid();
    if (response is Smb2TreeConnectResponse &&
        (response.shareFlags &
                Smb2TreeConnectResponse.SMB2_SHAREFLAG_ENCRYPT_DATA) !=
            0) {
      transport.encryptSession(session.sessionId);
    }
  }

  @override
  bool isSMB2() => true;

  @override
  Future close() async {
    Smb2TreeDisconnectRequest disconnectReq = Smb2TreeDisconnectRequest(config);
    prepare(disconnectReq);
    await transport.sendrecv(disconnectReq);
    await session.close();
  }
}
