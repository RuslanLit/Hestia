import 'dart:convert';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:pointycastle/export.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'attachment_crypto.dart' as attachment_crypto;
import 'auth_diagnostics.dart';
import 'ec_point.dart';

class CryptoService {
  CryptoService._();
  static final CryptoService instance = CryptoService._();

  static const _privateKeyPref = 'hestia_ecdh_private_key_v1';
  static const _publicKeyPref = 'hestia_ecdh_public_key_v1';
  static const _messagePrefix = 'HESTIA_TEXT_V2:';
  static const _attachmentPrefix = attachment_crypto.attachmentPrefix;
  static const _messageMacLabel = 'Hestia text v2';
  // resetOnError: false — flutter_secure_storage 10 wipes the stored values
  // when a read fails if this is left at its default (true). A failed read
  // must surface as an exception instead, and never erase the account.
  static const FlutterSecureStorage _secureStorage = FlutterSecureStorage(
    aOptions: AndroidOptions(resetOnError: false),
  );

  final ECDomainParameters _domain = ECDomainParameters('secp256r1');
  ECPrivateKey? _privateKey;
  String? _publicKeyBase64;

  Future<String> publicKeyBase64() async {
    await _ensureIdentityKey();
    return _publicKeyBase64!;
  }

  Future<Map<String, String>> exportIdentityForBackup() async {
    await _ensureIdentityKey();
    final privateKey = await _readSecureWithMigration(_privateKeyPref);
    final publicKey = await _readSecureWithMigration(_publicKeyPref);
    if (privateKey == null || publicKey == null) {
      throw StateError('Encryption identity is not available.');
    }
    return {
      'privateKey': privateKey,
      'publicKey': publicKey,
    };
  }

  Future<void> importIdentityFromBackup(Map<String, dynamic> json) async {
    final privateKey = json['privateKey'] as String?;
    final publicKey = json['publicKey'] as String?;
    if (privateKey == null ||
        privateKey.isEmpty ||
        publicKey == null ||
        publicKey.isEmpty) {
      throw StateError('Backup does not contain a valid encryption identity.');
    }

    await _writeSecure(_privateKeyPref, privateKey);
    await _writeSecure(_publicKeyPref, publicKey);
    _privateKey = null;
    _publicKeyBase64 = null;
    await _ensureIdentityKey();
  }

  bool isEncryptedTextPayload(String value) => value.startsWith(_messagePrefix);

  String fingerprintForPublicKey(String publicKeyBase64) {
    final digest = SHA256Digest().process(base64Decode(publicKeyBase64));
    final hex = digest
        .map((byte) => byte.toRadixString(16).padLeft(2, '0'))
        .join()
        .toUpperCase();
    final groups = <String>[];
    for (var i = 0; i < hex.length; i += 4) {
      groups.add(hex.substring(i, i + 4));
    }
    return groups.join(' ');
  }

  /// [messageId] and [sentAt] are protected like the text itself, so the
  /// server cannot present a message again under another id or time.
  Future<String> encryptText({
    required String plaintext,
    required String recipientPublicKeyBase64,
    required String messageId,
    DateTime? sentAt,
  }) async {
    await _ensureIdentityKey();

    final recipientPublicKey = _decodePublicKey(recipientPublicKeyBase64);
    final keyMaterial = _deriveConversationKeys(recipientPublicKey);
    final iv = _secureBytes(16);
    final time = (sentAt ?? DateTime.now()).millisecondsSinceEpoch;
    final ciphertext = _aesCbc(
      encrypt: true,
      key: keyMaterial.encryptionKey,
      iv: iv,
      input: Uint8List.fromList(utf8.encode(jsonEncode({
        'id': messageId,
        'sentAt': time,
        'text': plaintext,
      }))),
    );
    final mac = _hmacSha256(
      keyMaterial.macKey,
      attachment_crypto.envelopeMacInput(
        label: _messageMacLabel,
        iv: iv,
        ciphertext: ciphertext,
        senderPublicKey: _publicKeyBase64!,
        recipientPublicKey: recipientPublicKeyBase64,
        messageId: messageId,
        sentAt: time,
      ),
    );

    final payload = jsonEncode({
      'senderPublicKey': _publicKeyBase64,
      'recipientPublicKey': recipientPublicKeyBase64,
      'id': messageId,
      'sentAt': time,
      'iv': base64Encode(iv),
      'ciphertext': base64Encode(ciphertext),
      'mac': base64Encode(mac),
    });

    return '$_messagePrefix${base64Encode(utf8.encode(payload))}';
  }

  /// Key agreement happens here; base64, AES and HMAC over the (possibly very
  /// large) attachment run in a background isolate.
  Future<String> encryptAttachment({
    required String fileName,
    required String kind,
    required int sizeBytes,
    required Uint8List bytes,
    required String recipientPublicKeyBase64,
    required String messageId,
    DateTime? sentAt,
    Map<String, dynamic>? messageMetadata,
  }) async {
    await _ensureIdentityKey();

    final recipientPublicKey = _decodePublicKey(recipientPublicKeyBase64);
    final keyMaterial = _deriveConversationKeys(recipientPublicKey);
    return attachment_crypto.sealAttachment(
      attachment_crypto.AttachmentSealRequest(
        encryptionKey: keyMaterial.encryptionKey,
        macKey: keyMaterial.macKey,
        iv: _secureBytes(16),
        messageId: messageId,
        sentAt: (sentAt ?? DateTime.now()).millisecondsSinceEpoch,
        senderPublicKey: _publicKeyBase64!,
        recipientPublicKey: recipientPublicKeyBase64,
        fileName: fileName,
        kind: kind,
        sizeBytes: sizeBytes,
        bytes: bytes,
        messageMetadata: messageMetadata,
      ),
    );
  }

  /// [expectedSenderPublicKey] is the key we know for the contact the server
  /// says sent this message. A payload made with any other key is rejected:
  /// otherwise the server could encrypt a message with its own key and label
  /// it as coming from that contact. Returns null for anything that cannot be
  /// verified.
  Future<OpenedText?> decryptText(
    String value, {
    required String expectedSenderPublicKey,
  }) async {
    if (!value.startsWith(_messagePrefix)) {
      return null;
    }

    await _ensureIdentityKey();

    try {
      final encoded = value.substring(_messagePrefix.length);
      final payload = jsonDecode(utf8.decode(base64Decode(encoded)))
          as Map<String, dynamic>;
      final senderPublicKeyBase64 = payload['senderPublicKey'] as String;
      if (senderPublicKeyBase64 != expectedSenderPublicKey) {
        debugPrint('[CryptoService] decryptText: unexpected sender key');
        return null;
      }
      final messageId = payload['id'] as String;
      final sentAt = payload['sentAt'] as int;
      final iv = base64Decode(payload['iv'] as String);
      final ciphertext = base64Decode(payload['ciphertext'] as String);
      final mac = base64Decode(payload['mac'] as String);

      final senderPublicKey = _decodePublicKey(senderPublicKeyBase64);
      final keyMaterial = _deriveConversationKeys(senderPublicKey);
      final expectedMac = _hmacSha256(
        keyMaterial.macKey,
        attachment_crypto.envelopeMacInput(
          label: _messageMacLabel,
          iv: iv,
          ciphertext: ciphertext,
          senderPublicKey: senderPublicKeyBase64,
          recipientPublicKey: payload['recipientPublicKey'] as String,
          messageId: messageId,
          sentAt: sentAt,
        ),
      );
      if (!_constantTimeEquals(mac, expectedMac)) {
        return null;
      }

      final plaintext = jsonDecode(utf8.decode(_aesCbc(
        encrypt: false,
        key: keyMaterial.encryptionKey,
        iv: Uint8List.fromList(iv),
        input: Uint8List.fromList(ciphertext),
      ))) as Map<String, dynamic>;
      if (plaintext['id'] != messageId || plaintext['sentAt'] != sentAt) {
        return null;
      }
      return OpenedText(
        text: plaintext['text'] as String,
        messageId: messageId,
        sentAt: sentAt,
      );
    } catch (error) {
      debugPrint('[CryptoService] decryptText failed: $error');
      return null;
    }
  }

  Future<DecryptedAttachmentData?> decryptAttachment(
    String value, {
    String? expectedSenderPublicKey,
  }) async {
    if (!value.startsWith(_attachmentPrefix)) {
      return null;
    }

    try {
      await _ensureIdentityKey();
      final header = await attachment_crypto.readAttachmentHeader(value);
      if (header == null) {
        return null;
      }
      if (expectedSenderPublicKey != null &&
          header.senderPublicKey != expectedSenderPublicKey) {
        throw StateError('Encrypted payload has an unexpected sender key');
      }
      final keyMaterial = _deriveConversationKeys(
        _decodePublicKey(header.senderPublicKey),
      );
      final opened = await attachment_crypto.openAttachment(
        attachment_crypto.AttachmentOpenRequest(
          value: value,
          encryptionKey: keyMaterial.encryptionKey,
          macKey: keyMaterial.macKey,
        ),
      );

      return DecryptedAttachmentData(
        messageId: opened.messageId,
        sentAt: opened.sentAt,
        name: opened.name,
        kind: opened.kind,
        sizeBytes: opened.sizeBytes,
        bytes: opened.bytes,
        messageMetadata: opened.messageMetadata,
      );
    } catch (error) {
      debugPrint('[CryptoService] decryptAttachment failed: $error');
      return null;
    }
  }

  Future<void> _ensureIdentityKey() async {
    if (_privateKey != null && _publicKeyBase64 != null) {
      return;
    }

    final storedPrivateKey = await _readSecureWithMigration(_privateKeyPref);
    final storedPublicKey = await _readSecureWithMigration(_publicKeyPref);

    if (storedPrivateKey != null && storedPublicKey != null) {
      _privateKey = ECPrivateKey(_decodeBigInt(storedPrivateKey), _domain);
      _publicKeyBase64 = storedPublicKey;
      return;
    }

    AuthDiagnostics.event(
      'CryptoService: no identity key in secure storage '
      '(private=${storedPrivateKey != null} public=${storedPublicKey != null}); '
      'generating a NEW key pair',
    );
    final pair = _generateKeyPair();
    final privateKey = pair.privateKey as ECPrivateKey;
    final publicKey = pair.publicKey as ECPublicKey;

    final privateKeyBase64 = _encodeBigInt(privateKey.d!, 32);
    final publicKeyBase64 = base64Encode(publicKey.Q!.getEncoded(false));

    await _writeSecure(_privateKeyPref, privateKeyBase64);
    await _writeSecure(_publicKeyPref, publicKeyBase64);

    _privateKey = privateKey;
    _publicKeyBase64 = publicKeyBase64;
  }

  AsymmetricKeyPair<PublicKey, PrivateKey> _generateKeyPair() {
    final generator = ECKeyGenerator()
      ..init(
        ParametersWithRandom(
          ECKeyGeneratorParameters(_domain),
          _secureRandom(),
        ),
      );

    return generator.generateKeyPair();
  }

  ECPublicKey _decodePublicKey(String publicKeyBase64) {
    return ECPublicKey(
      decodeP256PublicKey(_domain.curve, base64Decode(publicKeyBase64)),
      _domain,
    );
  }

  _ConversationKeys _deriveConversationKeys(ECPublicKey peerPublicKey) {
    final agreement = ECDHBasicAgreement()..init(_privateKey!);
    final sharedSecret = agreement.calculateAgreement(peerPublicKey);
    final secretBytes = _bigIntToBytes(sharedSecret, 32);
    final digest = SHA256Digest();

    final encryptionKey = digest.process(
      _concat([
        utf8.encode('Hestia E2EE encryption key v1'),
        secretBytes,
      ]),
    );
    final macKey = digest.process(
      _concat([
        utf8.encode('Hestia E2EE mac key v1'),
        secretBytes,
      ]),
    );

    return _ConversationKeys(encryptionKey: encryptionKey, macKey: macKey);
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

  SecureRandom _secureRandom() {
    final random = FortunaRandom();
    random.seed(KeyParameter(_secureBytes(32)));
    return random;
  }

  Uint8List _secureBytes(int length) {
    final random = Random.secure();
    return Uint8List.fromList(
      List<int>.generate(length, (_) => random.nextInt(256)),
    );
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

  String _encodeBigInt(BigInt value, int size) =>
      base64Encode(_bigIntToBytes(value, size));

  BigInt _decodeBigInt(String value) {
    var result = BigInt.zero;
    for (final byte in base64Decode(value)) {
      result = (result << 8) | BigInt.from(byte);
    }
    return result;
  }

  Uint8List _bigIntToBytes(BigInt value, int size) {
    final result = Uint8List(size);
    var current = value;
    for (var i = size - 1; i >= 0; i -= 1) {
      result[i] = (current & BigInt.from(0xff)).toInt();
      current = current >> 8;
    }
    return result;
  }

  Future<String?> _readSecureWithMigration(String key) async {
    final secureValue = await AuthDiagnostics.readSecureRetrying(
      _secureStorage,
      key,
      owner: 'CryptoService',
    );
    if (secureValue != null && secureValue.isNotEmpty) {
      final prefs = await SharedPreferences.getInstance();
      await prefs.remove(key);
      return secureValue;
    }
    final prefs = await SharedPreferences.getInstance();
    final legacyValue = prefs.getString(key);
    if (legacyValue == null || legacyValue.isEmpty) {
      return null;
    }
    await _writeSecure(key, legacyValue);
    await prefs.remove(key);
    return legacyValue;
  }

  Future<void> _writeSecure(String key, String value) =>
      _secureStorage.write(key: key, value: value);
}

class OpenedText {
  final String text;
  final String messageId;
  final int sentAt;

  const OpenedText({
    required this.text,
    required this.messageId,
    required this.sentAt,
  });
}

class DecryptedAttachmentData {
  final String messageId;
  final int sentAt;
  final String name;
  final String kind;
  final int sizeBytes;
  final Uint8List bytes;
  final Map<String, dynamic>? messageMetadata;

  const DecryptedAttachmentData({
    required this.messageId,
    required this.sentAt,
    required this.name,
    required this.kind,
    required this.sizeBytes,
    required this.bytes,
    this.messageMetadata,
  });
}

class _ConversationKeys {
  final Uint8List encryptionKey;
  final Uint8List macKey;

  const _ConversationKeys({
    required this.encryptionKey,
    required this.macKey,
  });
}
