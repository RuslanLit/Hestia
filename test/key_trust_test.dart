import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hestia/models/models.dart';
import 'package:hestia/services/key_trust.dart';
import 'package:hestia/services/storage_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

PeerKeyTrustState state(String? current, {String? pinned, String? verified}) =>
    peerKeyState(current: current, pinned: pinned, verified: verified);

void main() {
  test('first and unchanged key can be used', () {
    expect(state('a'), PeerKeyTrustState.untrusted);
    expect(state('a', pinned: 'a'), PeerKeyTrustState.untrusted);
    expect(state('a', pinned: 'a', verified: 'a'), PeerKeyTrustState.verified);
  });

  test('another key pauses verified and unverified contacts alike', () {
    expect(state('b', pinned: 'a'), PeerKeyTrustState.changed);
    expect(state('b', pinned: 'a', verified: 'a'), PeerKeyTrustState.changed);
    // Accepting does not replace verification for a verified contact.
    expect(state('b', pinned: 'b', verified: 'a'), PeerKeyTrustState.changed);
  });

  test('no key from the server', () {
    expect(state(null, pinned: 'a'), PeerKeyTrustState.missing);
    expect(state(''), PeerKeyTrustState.missing);
  });

  test('pinned and verified keys survive a backup round trip', () async {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
    final storage = StorageService.instance;
    await storage.init();
    await storage.savePinnedPeerPublicKey(peerUserId: 'u1', publicKey: 'a');
    await storage.saveTrustedPeerPublicKey(peerUserId: 'u2', publicKey: 'b');
    final pinned = storage.exportPinnedPeerKeys();
    final trusted = storage.exportTrustedPeerKeys();

    SharedPreferences.setMockInitialValues({});
    await storage.init();
    expect(storage.loadPinnedPeerPublicKey('u1'), isNull);
    await storage.importPinnedPeerKeys(pinned);
    await storage.importTrustedPeerKeys(trusted);
    expect(storage.loadPinnedPeerPublicKey('u1'), 'a');
    expect(storage.loadTrustedPeerPublicKey('u2'), 'b');
  });
}
