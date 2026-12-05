import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hestia/services/attachment_crypto.dart';
import 'package:hestia/services/crypto_service.dart';
import 'package:pointycastle/export.dart' show ECDomainParameters;
import 'package:shared_preferences/shared_preferences.dart';

Uint8List _random(int length, [int seed = 1]) {
  final random = Random(seed);
  return Uint8List.fromList(
    List<int>.generate(length, (_) => random.nextInt(256)),
  );
}

/// Rewrites one field of a sealed payload without touching the MAC.
String _tamper(String sealed, String field, Object value) {
  final payload = jsonDecode(
    utf8.decode(base64Decode(sealed.substring(attachmentPrefix.length))),
  ) as Map<String, dynamic>;
  payload[field] = value;
  return '$attachmentPrefix${base64Encode(utf8.encode(jsonEncode(payload)))}';
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final encKey = _random(32, 11);
  final macKey = _random(32, 12);
  const sender = 'c2VuZGVyLWtleQ==';
  const recipient = 'cmVjaXBpZW50LWtleQ==';

  AttachmentSealRequest seal(Uint8List bytes) => AttachmentSealRequest(
        messageId: 'msg-1',
        sentAt: 1000,
        encryptionKey: encKey,
        macKey: macKey,
        iv: _random(16, 3),
        senderPublicKey: sender,
        recipientPublicKey: recipient,
        fileName: 'video.mp4',
        kind: 'video',
        sizeBytes: bytes.length,
        bytes: bytes,
        messageMetadata: const {'replyToMessageId': 'm1'},
      );

  AttachmentOpenRequest open(String value) => AttachmentOpenRequest(
        value: value,
        encryptionKey: encKey,
        macKey: macKey,
      );

  group('attachment format (isolate implementation)', () {
    test('5 MB of random bytes survive encrypt -> decrypt', () async {
      final data = _random(5 * 1024 * 1024);
      final sealed = await sealAttachment(seal(data));
      expect(sealed.startsWith('HESTIA_FILE_V2:'), isTrue);

      final opened = await openAttachment(open(sealed));
      expect(opened.bytes, data);
      expect(opened.name, 'video.mp4');
      expect(opened.kind, 'video');
      expect(opened.sizeBytes, data.length);
      expect(opened.messageMetadata, {'replyToMessageId': 'm1'});
    });

    test('id and time come back and cannot be changed', () async {
      final sealed = await sealAttachment(seal(_random(2048)));
      final opened = await openAttachment(open(sealed));
      expect(opened.messageId, 'msg-1');
      expect(opened.sentAt, 1000);
      for (final forged in [
        _tamper(sealed, 'id', 'msg-2'),
        _tamper(sealed, 'sentAt', 2000),
        _tamper(sealed, 'ciphertext', base64Encode(_random(64))),
        sealed.replaceFirst('HESTIA_FILE_V2:', 'HESTIA_FILE_V1:'),
      ]) {
        await expectLater(openAttachment(open(forged)), throwsA(anything));
      }
    });

    test('header is readable without decrypting', () async {
      final sealed = await sealAttachment(seal(_random(4096)));
      final header = await readAttachmentHeader(sealed);
      expect(header?.senderPublicKey, sender);
      expect(header?.recipientPublicKey, recipient);
      expect(await readAttachmentHeader('not an attachment'), isNull);
    });
  });

  group('CryptoService attachments', () {
    setUp(() {
      SharedPreferences.setMockInitialValues({});
      FlutterSecureStorage.setMockInitialValues({});
    });

    test('round trip and expectedSenderPublicKey check', () async {
      final crypto = CryptoService.instance;
      final own = await crypto.publicKeyBase64();
      final data = _random(5 * 1024 * 1024, 9);

      // Sent to ourselves: ECDH with our own key is symmetric.
      final sealed = await crypto.encryptAttachment(
        fileName: 'photo.jpg',
        kind: 'image',
        sizeBytes: data.length,
        bytes: data,
        recipientPublicKeyBase64: own,
        messageId: 'msg-1',
      );

      final ok = await crypto.decryptAttachment(
        sealed,
        expectedSenderPublicKey: own,
      );
      expect(ok, isNotNull);
      expect(ok!.bytes, data);
      expect(ok.name, 'photo.jpg');

      // The server cannot relabel a payload as coming from another contact.
      final other = base64Encode(
        (ECDomainParameters('secp256r1').curve.decodePoint(base64Decode(own))!
                .twice()!)
            .getEncoded(false),
      );
      expect(
        await crypto.decryptAttachment(sealed, expectedSenderPublicKey: other),
        isNull,
      );
      expect(await crypto.decryptAttachment('plain text'), isNull);
    });
  });
}
