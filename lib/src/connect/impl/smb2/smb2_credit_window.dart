import 'dart:math';
import 'server_message_block2_request.dart';

/// Sequential SMB2 credit and MessageId accounting. Every credit consumed
/// reserves a consecutive MessageId, including for multi-credit READ requests.
class Smb2CreditWindow {
  int available = 0;
  int nextMessageId = 2;

  void prepare(ServerMessageBlock2Request request,
      {required bool multiCredit, int desiredCredits = 512}) {
    final requests = <ServerMessageBlock2Request>[];
    for (ServerMessageBlock2Request? current = request;
        current != null;
        current = current.getNext()) {
      requests.add(current);
    }
    final charges = requests
        .map((r) => multiCredit ? max(1, r.getCreditCost()) : 1)
        .toList();
    if (charges.fold(0, (int sum, n) => sum + n) > available) {
      throw StateError('Insufficient SMB2 credits for compound request');
    }
    for (var i = 0; i < requests.length; i++) {
      final r = requests[i];
      r.creditCharge = multiCredit ? charges[i] : 0;
      r.setMid(reserve(charges[i]));
      r.setRequestCredits(max(1, desiredCredits - available));
    }
  }

  int reserve(int charge) {
    if (charge < 1 || charge > available) {
      throw StateError('Insufficient SMB2 credits for request');
    }
    final first = nextMessageId;
    available -= charge;
    nextMessageId += charge;
    return first;
  }

  void grant(int credits) {
    RangeError.checkValueInInterval(credits, 0, 65535, 'credits');
    available += credits;
  }
}
