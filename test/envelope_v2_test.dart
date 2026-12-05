import 'dart:convert';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hestia/services/crypto_service.dart';
import 'package:hestia/services/replay_guard.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
  });

  test('text: id and time are protected, V1 is refused', () async {
    final crypto = CryptoService.instance;
    final own = await crypto.publicKeyBase64();
    final sealed = await crypto.encryptText(
      plaintext: 'hello',
      recipientPublicKeyBase64: own,
      messageId: 'm1',
      sentAt: DateTime.fromMillisecondsSinceEpoch(5000),
    );
    Future<OpenedText?> open(String value) =>
        crypto.decryptText(value, expectedSenderPublicKey: own);

    final opened = await open(sealed);
    expect(opened!.text, 'hello');
    expect(opened.messageId, 'm1');
    expect(opened.sentAt, 5000);

    const prefix = 'HESTIA_TEXT_V2:';
    String forge(String field, Object value) {
      final payload = jsonDecode(
        utf8.decode(base64Decode(sealed.substring(prefix.length))),
      ) as Map<String, dynamic>;
      payload[field] = value;
      return '$prefix${base64Encode(utf8.encode(jsonEncode(payload)))}';
    }

    expect(await open(forge('id', 'm2')), isNull);
    expect(await open(forge('sentAt', 6000)), isNull);
    expect(await open(sealed.replaceFirst('V2', 'V1')), isNull);
    expect(await open('plain'), isNull);
  });

  test('replays and out-of-range times are refused', () async {
    final guard = ReplayGuard.instance;
    final now = DateTime(2030, 6, 15, 12);
    int at(Duration offset) => now.add(offset).millisecondsSinceEpoch;
    Future<Freshness> check(String id, Duration offset) =>
        guard.check('u1', id, at(offset), now: now);

    expect(await check('a', Duration.zero), Freshness.fresh);
    await guard.record('u1', 'a', at(Duration.zero), now: now);
    expect(await check('a', Duration.zero), Freshness.replayed);
    expect(await check('b', const Duration(days: -6)), Freshness.fresh);
    expect(await check('b', const Duration(days: -8)), Freshness.tooOld);
    expect(await check('b', const Duration(hours: 23)), Freshness.fresh);
    expect(await check('b', const Duration(hours: 25)), Freshness.fromFuture);

    // Entries too old to be accepted anyway are forgotten.
    await guard.record('u1', 'c', at(Duration.zero),
        now: now.add(const Duration(days: 9)));
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString('e2eSeenIds'), '{}');
  });
}
