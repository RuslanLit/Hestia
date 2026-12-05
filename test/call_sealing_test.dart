import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hestia/services/call_sealing.dart';
import 'package:hestia/services/crypto_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  // One identity plays both sides: what is encrypted to our own key can be
  // opened expecting our own key.
  late String key;
  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
    key = await CryptoService.instance.publicKeyBase64();
  });

  const offer = {
    'type': 'call_sdp_offer',
    'callId': 'c1',
    'toUserId': 'u2',
    'fromUserId': 'u1',
    'sdp': 'v=0 a=fingerprint:sha-256 AA:BB',
  };

  test('SDP and ICE are not readable on the way and come back whole', () async {
    final sealed = await sealCallSignal(offer, key);
    expect(sealed.containsKey('sdp'), isFalse);
    expect(sealed.toString(), isNot(contains('fingerprint')));
    expect(await openCallSignal(sealed, key), offer);

    // The same envelope a second time is a replay.
    expect(await openCallSignal(sealed, key), isNull);

    const ice = {
      'type': 'call_ice',
      'callId': 'c1',
      'candidate': 'candidate:1 1 udp 1 10.0.0.1 5 typ host',
      'sdpMid': '0',
      'sdpMLineIndex': 0,
    };
    final sealedIce = await sealCallSignal(ice, key);
    expect(sealedIce.keys, unorderedEquals(['type', 'callId', 'sealed']));
    expect(await openCallSignal(sealedIce, key), ice);
  });

  test('unverifiable signals are refused', () async {
    final sealed = await sealCallSignal(offer, key);
    final envelope = sealed['sealed'] as String;
    final damaged = envelope.replaceRange(
      envelope.length - 12,
      envelope.length - 11,
      envelope[envelope.length - 12] == 'A' ? 'B' : 'A',
    );
    for (final signal in <Map<String, dynamic>>[
      offer, // plain SDP, as a server in the middle would send it
      {...sealed, 'sealed': damaged},
      {...sealed, 'callId': 'c2'},
      {...sealed, 'type': 'call_sdp_answer'},
    ]) {
      expect(await openCallSignal(signal, key), isNull, reason: '$signal');
    }
    // Sealed by someone else than the expected contact.
    expect(await openCallSignal(sealed, '${key}x'), isNull);
  });

  test('plain fields next to the envelope are ignored', () async {
    final sealed = await sealCallSignal(offer, key);
    final opened = await openCallSignal({...sealed, 'sdp': 'injected'}, key);
    expect(opened!['sdp'], offer['sdp']);
  });
}
