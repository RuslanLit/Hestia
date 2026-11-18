import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hestia/services/attachment_crypto.dart';
import 'package:hestia/services/crypto_service.dart';
import 'package:pointycastle/export.dart';
import 'package:shared_preferences/shared_preferences.dart';

Uint8List _random(int length, [int seed = 1]) {
  final random = Random(seed);
  return Uint8List.fromList(
    List<int>.generate(length, (_) => random.nextInt(256)),
  );
}

Uint8List _concat(List<List<int>> chunks) =>
    Uint8List.fromList([for (final c in chunks) ...c]);

Uint8List _hmac(Uint8List key, Uint8List data) {
  final hmac = HMac(SHA256Digest(), 64)..init(KeyParameter(key));
  return hmac.process(data);
}

Uint8List _cbc(bool encrypt, Uint8List key, Uint8List iv, Uint8List input) {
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

/// Independent copy of the pre-isolate implementation (the wire format that
/// shipped before), used to prove both directions stay compatible.
String _legacySeal({
  required Uint8List encKey,
  required Uint8List macKey,
  required String sender,
  required String recipient,
  required Uint8List bytes,
}) {
  final plaintext = jsonEncode({
    'name': 'legacy.bin',
    'kind': 'document',
    'sizeBytes': bytes.length,
    'base64': base64Encode(bytes),
  });
  final iv = _random(16, 7);
  final ciphertext =
      _cbc(true, encKey, iv, Uint8List.fromList(utf8.encode(plaintext)));
  final mac = _hmac(
    macKey,
    _concat([
      utf8.encode('Hestia attachment v1'),
      iv,
      ciphertext,
      utf8.encode(sender),
      utf8.encode(recipient),
    ]),
  );
  final payload = jsonEncode({
    'senderPublicKey': sender,
    'recipientPublicKey': recipient,
    'iv': base64Encode(iv),
    'ciphertext': base64Encode(ciphertext),
    'mac': base64Encode(mac),
  });
  return 'HESTIA_FILE_V1:${base64Encode(utf8.encode(payload))}';
}

Uint8List _legacyOpen({
  required Uint8List encKey,
  required Uint8List macKey,
  required String value,
}) {
  final payload = jsonDecode(
    utf8.decode(base64Decode(value.substring('HESTIA_FILE_V1:'.length))),
  ) as Map<String, dynamic>;
  final iv = base64Decode(payload['iv'] as String);
  final ciphertext = base64Decode(payload['ciphertext'] as String);
  final mac = base64Decode(payload['mac'] as String);
  final expected = _hmac(
    macKey,
    _concat([
      utf8.encode('Hestia attachment v1'),
      iv,
      ciphertext,
      utf8.encode(payload['senderPublicKey'] as String),
      utf8.encode(payload['recipientPublicKey'] as String),
    ]),
  );
  expect(mac, expected, reason: 'legacy MAC check must pass');
  final json = jsonDecode(
    utf8.decode(_cbc(false, encKey, Uint8List.fromList(iv), ciphertext)),
  ) as Map<String, dynamic>;
  return base64Decode(json['base64'] as String);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final encKey = _random(32, 11);
  final macKey = _random(32, 12);
  const sender = 'c2VuZGVyLWtleQ==';
  const recipient = 'cmVjaXBpZW50LWtleQ==';

  AttachmentSealRequest seal(Uint8List bytes) => AttachmentSealRequest(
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
        ownPublicKey: recipient,
      );

  group('attachment format (isolate implementation)', () {
    test('5 MB of random bytes survive encrypt -> decrypt', () async {
      final data = _random(5 * 1024 * 1024);
      final sealed = await sealAttachment(seal(data));
      expect(sealed.startsWith('HESTIA_FILE_V1:'), isTrue);

      final opened = await openAttachment(open(sealed));
      expect(opened.bytes, data);
      expect(opened.name, 'video.mp4');
      expect(opened.kind, 'video');
      expect(opened.sizeBytes, data.length);
      expect(opened.messageMetadata, {'replyToMessageId': 'm1'});
    });

    test('new output opens with the previous implementation', () async {
      final data = _random(100 * 1024, 5);
      final sealed = await sealAttachment(seal(data));
      expect(
        _legacyOpen(encKey: encKey, macKey: macKey, value: sealed),
        data,
      );
    });

    test('previous output opens with the new implementation', () async {
      final data = _random(100 * 1024, 6);
      final legacy = _legacySeal(
        encKey: encKey,
        macKey: macKey,
        sender: sender,
        recipient: recipient,
        bytes: data,
      );
      final opened = await openAttachment(open(legacy));
      expect(opened.bytes, data);
      expect(opened.name, 'legacy.bin');
    });

    test('a tampered payload is rejected', () async {
      final sealed = await sealAttachment(seal(_random(2048)));
      final payload = jsonDecode(
        utf8.decode(base64Decode(sealed.substring('HESTIA_FILE_V1:'.length))),
      ) as Map<String, dynamic>;
      final cipher = base64Decode(payload['ciphertext'] as String);
      cipher[0] ^= 1;
      payload['ciphertext'] = base64Encode(cipher);
      final tampered =
          'HESTIA_FILE_V1:${base64Encode(utf8.encode(jsonEncode(payload)))}';
      expect(openAttachment(open(tampered)), throwsA(isA<StateError>()));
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
