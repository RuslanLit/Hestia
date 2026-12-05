import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:pointycastle/export.dart';

/// Pure, isolate-safe implementation of the HESTIA_FILE_V2 attachment format.
///
/// Nothing here touches CryptoService or any singleton: the conversation keys
/// are derived on the main isolate and only their bytes are passed in.
const attachmentPrefix = 'HESTIA_FILE_V2:';
const attachmentMacLabel = 'Hestia attachment v2';

/// What the MAC of a V2 envelope covers. Every field is preceded by its
/// length, so bytes cannot be moved from one field into the next.
Uint8List envelopeMacInput({
  required String label,
  required Uint8List iv,
  required Uint8List ciphertext,
  required String senderPublicKey,
  required String recipientPublicKey,
  required String messageId,
  required int sentAt,
}) {
  return _concat([
    for (final field in [
      utf8.encode(label),
      iv,
      ciphertext,
      utf8.encode(senderPublicKey),
      utf8.encode(recipientPublicKey),
      utf8.encode(messageId),
      utf8.encode('$sentAt'),
    ]) ...[
      [
        field.length >> 24 & 0xff,
        field.length >> 16 & 0xff,
        field.length >> 8 & 0xff,
        field.length & 0xff,
      ],
      field,
    ],
  ]);
}

class AttachmentSealRequest {
  final Uint8List encryptionKey;
  final Uint8List macKey;
  final Uint8List iv;
  final String senderPublicKey;
  final String recipientPublicKey;
  final String fileName;
  final String kind;
  final int sizeBytes;
  final Uint8List bytes;
  final Map<String, dynamic>? messageMetadata;
  final String messageId;
  final int sentAt;

  const AttachmentSealRequest({
    required this.messageId,
    required this.sentAt,
    required this.encryptionKey,
    required this.macKey,
    required this.iv,
    required this.senderPublicKey,
    required this.recipientPublicKey,
    required this.fileName,
    required this.kind,
    required this.sizeBytes,
    required this.bytes,
    this.messageMetadata,
  });
}

class AttachmentOpenRequest {
  final String value;
  final Uint8List encryptionKey;
  final Uint8List macKey;

  const AttachmentOpenRequest({
    required this.value,
    required this.encryptionKey,
    required this.macKey,
  });
}

class AttachmentHeader {
  final String senderPublicKey;
  final String? recipientPublicKey;

  const AttachmentHeader(this.senderPublicKey, this.recipientPublicKey);
}

class OpenedAttachment {
  /// Authenticated: part of both the MAC and the ciphertext.
  final String messageId;
  final int sentAt;
  final String name;
  final String kind;
  final int sizeBytes;
  final Uint8List bytes;
  final Map<String, dynamic>? messageMetadata;

  const OpenedAttachment({
    required this.messageId,
    required this.sentAt,
    required this.name,
    required this.kind,
    required this.sizeBytes,
    required this.bytes,
    this.messageMetadata,
  });
}

/// Runs [sealAttachmentSync] off the UI isolate (inline on the web).
Future<String> sealAttachment(AttachmentSealRequest request) =>
    compute(sealAttachmentSync, request);

/// Runs [openAttachmentSync] off the UI isolate (inline on the web).
Future<OpenedAttachment> openAttachment(AttachmentOpenRequest request) =>
    compute(openAttachmentSync, request);

/// Reads the sender/recipient keys without decrypting. The keys are the first
/// fields of the payload, so a short base64 prefix is normally enough; the
/// full payload is only parsed (off the UI isolate) for foreign layouts.
Future<AttachmentHeader?> readAttachmentHeader(String value) async {
  if (!value.startsWith(attachmentPrefix)) {
    return null;
  }
  final quick = _quickHeader(value);
  if (quick != null) {
    return quick;
  }
  return compute(_slowHeader, value);
}

AttachmentHeader? _quickHeader(String value) {
  final encoded = value.substring(attachmentPrefix.length);
  final take = encoded.length < 1024 ? encoded.length : 1024;
  final prefix = encoded.substring(0, take - take % 4);
  try {
    final text = utf8.decode(base64Decode(prefix), allowMalformed: true);
    final sender = RegExp(r'"senderPublicKey":"([^"]+)"').firstMatch(text);
    if (sender == null) {
      return null;
    }
    final recipient =
        RegExp(r'"recipientPublicKey":"([^"]+)"').firstMatch(text);
    return AttachmentHeader(sender.group(1)!, recipient?.group(1));
  } catch (_) {
    return null;
  }
}

AttachmentHeader? _slowHeader(String value) {
  try {
    final payload = jsonDecode(
      utf8.decode(base64Decode(value.substring(attachmentPrefix.length))),
    ) as Map<String, dynamic>;
    return AttachmentHeader(
      payload['senderPublicKey'] as String,
      payload['recipientPublicKey'] as String?,
    );
  } catch (_) {
    return null;
  }
}

String sealAttachmentSync(AttachmentSealRequest r) {
  final plaintext = jsonEncode({
    'id': r.messageId,
    'sentAt': r.sentAt,
    'name': r.fileName,
    'kind': r.kind,
    'sizeBytes': r.sizeBytes,
    'base64': base64Encode(r.bytes),
    if (r.messageMetadata != null) 'messageMetadata': r.messageMetadata,
  });
  final ciphertext = _aesCbc(
    encrypt: true,
    key: r.encryptionKey,
    iv: r.iv,
    input: Uint8List.fromList(utf8.encode(plaintext)),
  );
  final mac = _hmacSha256(
    r.macKey,
    envelopeMacInput(
      label: attachmentMacLabel,
      iv: r.iv,
      ciphertext: ciphertext,
      senderPublicKey: r.senderPublicKey,
      recipientPublicKey: r.recipientPublicKey,
      messageId: r.messageId,
      sentAt: r.sentAt,
    ),
  );
  // The keys stay first: readAttachmentHeader looks only at the beginning.
  final payload = jsonEncode({
    'senderPublicKey': r.senderPublicKey,
    'recipientPublicKey': r.recipientPublicKey,
    'id': r.messageId,
    'sentAt': r.sentAt,
    'iv': base64Encode(r.iv),
    'ciphertext': base64Encode(ciphertext),
    'mac': base64Encode(mac),
  });
  return '$attachmentPrefix${base64Encode(utf8.encode(payload))}';
}

OpenedAttachment openAttachmentSync(AttachmentOpenRequest r) {
  if (!r.value.startsWith(attachmentPrefix)) {
    throw StateError('Unsupported attachment format');
  }
  final encoded = r.value.substring(attachmentPrefix.length);
  final payload = jsonDecode(utf8.decode(base64Decode(encoded)))
      as Map<String, dynamic>;
  final messageId = payload['id'] as String;
  final sentAt = payload['sentAt'] as int;
  final iv = base64Decode(payload['iv'] as String);
  final ciphertext = base64Decode(payload['ciphertext'] as String);
  final mac = base64Decode(payload['mac'] as String);

  final expectedMac = _hmacSha256(
    r.macKey,
    envelopeMacInput(
      label: attachmentMacLabel,
      iv: iv,
      ciphertext: ciphertext,
      senderPublicKey: payload['senderPublicKey'] as String,
      recipientPublicKey: payload['recipientPublicKey'] as String,
      messageId: messageId,
      sentAt: sentAt,
    ),
  );
  if (!_constantTimeEquals(mac, expectedMac)) {
    throw StateError('Encrypted payload verification failed');
  }

  final plaintext = _aesCbc(
    encrypt: false,
    key: r.encryptionKey,
    iv: Uint8List.fromList(iv),
    input: Uint8List.fromList(ciphertext),
  );
  final json = jsonDecode(utf8.decode(plaintext)) as Map<String, dynamic>;
  if (json['id'] != messageId || json['sentAt'] != sentAt) {
    throw StateError('Encrypted payload id or time mismatch');
  }
  final data = base64Decode(json['base64'] as String);
  return OpenedAttachment(
    messageId: messageId,
    sentAt: sentAt,
    name: json['name'] as String? ?? 'attachment.bin',
    kind: json['kind'] as String? ?? 'document',
    sizeBytes: json['sizeBytes'] as int? ?? data.length,
    bytes: Uint8List.fromList(data),
    messageMetadata: json['messageMetadata'] is Map
        ? Map<String, dynamic>.from(json['messageMetadata'] as Map)
        : null,
  );
}

Uint8List _aesCbc({
  required bool encrypt,
  required Uint8List key,
  required Uint8List iv,
  required Uint8List input,
}) {
  final cipher = PaddedBlockCipherImpl(
    PKCS7Padding(),
    CBCBlockCipher(AESEngine()),
  )..init(
      encrypt,
      PaddedBlockCipherParameters<ParametersWithIV<KeyParameter>, Null>(
        ParametersWithIV(KeyParameter(key), iv),
        null,
      ),
    );
  return cipher.process(input);
}

Uint8List _hmacSha256(Uint8List key, Uint8List input) {
  final hmac = HMac(SHA256Digest(), 64)..init(KeyParameter(key));
  return hmac.process(input);
}

Uint8List _concat(List<List<int>> chunks) {
  final length = chunks.fold<int>(0, (sum, chunk) => sum + chunk.length);
  final result = Uint8List(length);
  var offset = 0;
  for (final chunk in chunks) {
    result.setRange(offset, offset + chunk.length, chunk);
    offset += chunk.length;
  }
  return result;
}

bool _constantTimeEquals(List<int> left, List<int> right) {
  if (left.length != right.length) {
    return false;
  }
  var diff = 0;
  for (var i = 0; i < left.length; i += 1) {
    diff |= left[i] ^ right[i];
  }
  return diff == 0;
}
