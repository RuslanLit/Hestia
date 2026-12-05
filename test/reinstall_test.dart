import 'dart:convert';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hestia/models/models.dart';
import 'package:hestia/services/chat_service.dart';
import 'package:hestia/services/crypto_service.dart';
import 'package:hestia/services/storage_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// A fresh installation: nothing in either storage, nothing in memory.
Future<void> wipePhone() async {
  SharedPreferences.setMockInitialValues({});
  FlutterSecureStorage.setMockInitialValues({});
  CryptoService.instance.forgetCachedKey();
  await StorageService.instance.init();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final crypto = CryptoService.instance;
  final chat = ChatService.instance;

  /// What the contact's phone gets from the server.
  Future<void> serverReportsKey(String userId, String key) =>
      chat.handleServerMessage(jsonEncode({
        'type': 'users',
        'users': [
          {'userId': userId, 'nickname': 'A', 'online': true, 'publicKey': key},
        ],
      }));

  PeerKeyInfo info(String userId) => chat.peerKeyInfo(userId, 'A');

  /// A's key before and after the reinstall.
  Future<(String, String)> reinstall() async {
    await wipePhone();
    final before = await crypto.publicKeyBase64();
    // A restart keeps the key...
    crypto.forgetCachedKey();
    expect(await crypto.publicKeyBase64(), before);
    // ...a reinstall does not.
    await wipePhone();
    final after = await crypto.publicKeyBase64();
    expect(after, isNot(before));
    return (before, after);
  }

  test('after a reinstall an unverified contact is paused until accepting',
      () async {
    final (before, after) = await reinstall();
    await wipePhone(); // now playing the contact's phone
    await serverReportsKey('a1', before);
    expect(info('a1').canSend, isTrue);

    await serverReportsKey('a1', after);
    expect(info('a1').state, PeerKeyTrustState.changed);
    expect(info('a1').canSend, isFalse);
    expect(info('a1').wasVerified, isFalse); // "Accept new key" is offered

    await chat.acceptPeerKey('a1', 'A', shownPublicKey: after);
    expect(info('a1').state, PeerKeyTrustState.untrusted);
    expect(info('a1').canSend, isTrue);
  });

  test('a verified contact has to be verified again', () async {
    final (before, after) = await reinstall();
    await wipePhone();
    await serverReportsKey('a2', before);
    await chat.trustPeerKey('a2', 'A', shownPublicKey: before);
    expect(info('a2').state, PeerKeyTrustState.verified);

    await serverReportsKey('a2', after);
    expect(info('a2').canSend, isFalse);
    expect(info('a2').wasVerified, isTrue);
    await expectLater(
      chat.acceptPeerKey('a2', 'A', shownPublicKey: after),
      throwsException,
    );
    expect(info('a2').canSend, isFalse);

    await chat.trustPeerKey('a2', 'A', shownPublicKey: after);
    expect(info('a2').state, PeerKeyTrustState.verified);
  });

  test('a damaged stored key is not quoted in the error', () async {
    await wipePhone();
    const damaged = 'c2VjcmV0LXNlY3JldA==!!';
    FlutterSecureStorage.setMockInitialValues({
      'hestia_ecdh_private_key_v1': damaged,
      'hestia_ecdh_public_key_v1': 'x',
    });
    crypto.forgetCachedKey();
    await expectLater(
      crypto.publicKeyBase64(),
      throwsA(predicate((error) => !'$error'.contains('c2Vj'))),
    );
  });
}
