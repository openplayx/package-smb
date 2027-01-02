import 'dart:async';
import 'dart:math';
import 'dart:typed_data';

import 'package:smb_connect/src/connect/smb_file.dart';
import 'package:smb_connect/src/connect/smb_tree.dart';
import 'package:smb_connect/src/connect/impl/smb1/com/smb_com_blank_response.dart';
import 'package:smb_connect/src/connect/impl/smb1/com/smb_com_close.dart';
import 'package:smb_connect/src/connect/impl/smb1/com/smb_com_read_and_x.dart';
import 'package:smb_connect/src/connect/impl/smb1/com/smb_com_read_and_x_response.dart';
import 'package:smb_connect/src/connect/impl/smb2/create/smb2_close_request.dart';
import 'package:smb_connect/src/connect/impl/smb2/create/smb2_close_response.dart';
import 'package:smb_connect/src/connect/impl/smb2/io/smb2_read_request.dart';
import 'package:smb_connect/src/connect/impl/smb2/io/smb2_read_response.dart';
import 'package:smb_connect/src/smb/request_param.dart';
import 'package:smb_connect/src/smb/nt_status.dart';
import 'package:smb_connect/src/exceptions.dart';
import 'package:smb_connect/src/smb_constants.dart';

int openReadNextNum = 0;

Stream<Uint8List> smbOpenRead(
    SmbFile file, SmbTree tree, Uint8List? fileId, int fid, int start,
    [int? length]) async* {
  // int openReadNum = openReadNextNum++;
  length = length ?? (file.size - start);
  var buffSize = min(length, 0xFFF);
  var position = 0;
  Uint8List buff = Uint8List(buffSize);
  do {
    var remain = length - position;
    var readLen = min(buff.length, remain);
    var res = await smbReadFromFile(
        file, tree, fileId, fid, buff, position + start, 0, readLen);
    if (readLen == buff.length) {
      yield buff;
    } else {
      yield Uint8List.view(buff.buffer, 0, readLen);
    }
    position += res;
  } while (position < length);
  await smbCloseFile(file, tree, fileId, fid);
}

void readAsync(SmbFile file, SmbTree tree, Uint8List? fileId, int fid,
    int start, int? length, StreamController<Uint8List> controller) async {
  length ??= (file.size - start);
  var buffSize = min(length, 0xFFF);
  // int index = 0;
  var position = 0;
  Uint8List buff = Uint8List(buffSize);
  do {
    var remain = length - position;
    var readLen = min(buff.length, remain);
    var res = await smbReadFromFile(
        file, tree, fileId, fid, buff, start + position, 0, readLen);
    if (readLen == buff.length) {
      controller.add(buff);
    } else {
      var lastBuff = Uint8List.view(buff.buffer, 0, readLen);
      controller.add(lastBuff);
    }
    position += res;
  } while (position < length);
  await smbCloseFile(file, tree, fileId, fid);
  await controller.close();
}

Stream<Uint8List> smbOpenRead2(
    SmbFile file, SmbTree tree, Uint8List? fileId, int fid, int start,
    [int? length]) {
  var controller = StreamController<Uint8List>.broadcast();
  readAsync(file, tree, fileId, fid, start, length, controller);
  return controller.stream;
}

Future<void> smbCloseFile(
    SmbFile file, SmbTree tree, Uint8List? fileId, int fid) async {
  if (tree.transport.isSMB2()) {
    Smb2CloseRequest closeReq =
        Smb2CloseRequest(tree.config, fileId: fileId, fileName: file.uncPath);
    closeReq.setCloseFlags(Smb2CloseResponse.SMB2_CLOSE_FLAG_POSTQUERY_ATTRIB);
    tree.prepare(closeReq);
    await tree.transport.sendrecv(closeReq, params: {RequestParam.NO_RETRY});
  } else {
    var lastWriteTime = 0;
    var closeReq = SmbComClose(tree.config, fid, lastWriteTime);
    var closeResp = SmbComBlankResponse(tree.config);
    tree.prepare(closeReq);
    await tree.transport.sendrecv(closeReq,
        response: closeResp, params: {RequestParam.NO_RETRY});
  }
}

Future<int> smbReadFromFile(SmbFile file, SmbTree tree, Uint8List? fileId,
    int fid, Uint8List b, int position, int off, int len,
    {bool pipelined = false}) async {
  if (len == 0) return 0;
  if (tree.transport.isSMB2()) {
    // Pipelined reads may run concurrently on the connection and wait for
    // credits; the others keep the one-request-at-a-time path.
    final count = min(
        len,
        pipelined
            ? tree.transport.maximumReadRequestSize
            : tree.transport.maximumReadSize);
    if (count <= 0) throw SmbException('No SMB2 read credits available');
    final request = Smb2ReadRequest(tree.config, fileId!, b, off,
        readLength: count, offset: position);
    tree.prepare(request);
    final response = pipelined
        ? await tree.transport.sendrecvPipelined<Smb2ReadResponse>(request)
        : await tree.transport.sendrecv<Smb2ReadResponse>(request,
            params: {RequestParam.NO_RETRY});
    if (response.status == NtStatus.NT_STATUS_END_OF_FILE) return 0;
    if (response.status != NtStatus.NT_STATUS_OK) {
      throw SmbException.code(response.status);
    }
    if (response.dataLength > count) {
      throw SmbException('SMB2 read response exceeds requested length');
    }
    return response.dataLength;
  }
  int fp = position;
  int start = fp;
  int type = SmbConstants.TYPE_FILESYSTEM; //file.getType();

  SmbComReadAndXResponse response = SmbComReadAndXResponse(tree.config, b, off);
  int r, n;
  int blockSize = 64936;
  // (type == SmbConstants.TYPE_FILESYSTEM) ? readSizeFile : readSize;
  do {
    r = len > blockSize ? blockSize : len;

    SmbComReadAndX request =
        SmbComReadAndX(tree.config, fid, fp, r, andx: null);
    if (type == SmbConstants.TYPE_NAMED_PIPE) {
      request.minCount = 1024;
      request.maxCount = 1024;
      request.remaining = 1024;
    } else {
      // For a file this field holds the upper half of the length, and older
      // servers refuse what is too long.
      request.maxCount = r & 0xFFFF;
      request.setOpenTimeout((r >> 16) & 0xFFFF);
    }
    tree.prepare(request);
    response = await tree.transport
        .sendrecv(request, response: response, params: {RequestParam.NO_RETRY});
    // th.send(request, response: response, params: {RequestParam.NO_RETRY});
    if (response.errorCode != NtStatus.NT_STATUS_OK &&
        response.errorCode != NtStatus.NT_STATUS_BUFFER_OVERFLOW &&
        response.errorCode != NtStatus.NT_STATUS_END_OF_FILE) {
      throw SmbException.code(SmbException.getStatusByCode(response.errorCode));
    }
    n = response.getDataLength();
    // } catch (se) {
    //   //SmbException
    //   if (type == SmbConstants.TYPE_NAMED_PIPE &&
    //       se.getNtStatus() == NtStatus.NT_STATUS_PIPE_BROKEN) {
    //     return -1;
    //   }
    //   throw seToIoe(se);
    // }
    if (n <= 0) {
      return ((fp - start) > 0 ? fp - start : -1);
    }
    fp += n;
    len -= n;
    response.adjustOffset(n);
  } while (len > blockSize && n == r);
  // this used to be len > 0, but this is BS:
  // - InputStream.read gives no such guarantee
  // - otherwise the caller would need to figure out the block size, or otherwise might end up with very small
  // reads
  return (fp - start);
}
