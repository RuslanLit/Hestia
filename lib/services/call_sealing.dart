import 'dart:convert';
import 'dart:math';

import 'crypto_service.dart';
import 'replay_guard.dart';

/// Call setup data (SDP with the DTLS fingerprint, ICE candidates) travels in
/// the same end-to-end envelope as a text message. Otherwise the server could
/// replace it and sit in the middle of the call.
const sealedCallTypes = {'call_sdp_offer', 'call_sdp_answer', 'call_ice'};

const _secretFields = ['sdp', 'candidate', 'sdpMid', 'sdpMLineIndex'];

/// Replaces the secret fields of an outgoing signal with `sealed`. The type and
/// call id go inside too, so an envelope cannot be moved to another place.
Future<Map<String, dynamic>> sealCallSignal(
  Map<String, dynamic> signal,
  String peerPublicKey,
) async {
  final secret = <String, dynamic>{
    'type': signal['type'],
    'callId': signal['callId'],
    for (final field in _secretFields)
      if (signal[field] != null) field: signal[field],
  };
  return {
    for (final entry in signal.entries)
      if (!_secretFields.contains(entry.key)) entry.key: entry.value,
    'sealed': await CryptoService.instance.encryptText(
      plaintext: jsonEncode(secret),
      recipientPublicKeyBase64: peerPublicKey,
      messageId: 'call:${signal['callId']}:${Random.secure().nextInt(1 << 32)}',
    ),
  };
}

/// Returns the signal with the secret fields taken from the envelope, or null
/// if it cannot be verified: not sealed, another key, damaged, or made for
/// another call or signal type, out of date or already seen. Anything readable
/// next to the envelope is ignored.
Future<Map<String, dynamic>?> openCallSignal(
  Map<String, dynamic> signal,
  String peerPublicKey,
) async {
  final sealed = signal['sealed'];
  if (sealed is! String ||
      !CryptoService.instance.isEncryptedTextPayload(sealed)) {
    return null;
  }
  final envelope = await CryptoService.instance.decryptText(
    sealed,
    expectedSenderPublicKey: peerPublicKey,
  );
  if (envelope == null) {
    return null;
  }
  final sender = signal['fromUserId'] as String? ?? '';
  final guard = ReplayGuard.instance;
  if (await guard.check(sender, envelope.messageId, envelope.sentAt) !=
      Freshness.fresh) {
    return null;
  }
  final Object? secret;
  try {
    secret = jsonDecode(envelope.text);
  } on FormatException {
    return null;
  }
  if (secret is! Map ||
      secret['type'] != signal['type'] ||
      secret['callId'] != signal['callId']) {
    return null;
  }
  await guard.record(sender, envelope.messageId, envelope.sentAt);
  return {
    for (final entry in signal.entries)
      if (entry.key != 'sealed' && !_secretFields.contains(entry.key))
        entry.key: entry.value,
    for (final field in _secretFields)
      if (secret[field] != null) field: secret[field],
  };
}
