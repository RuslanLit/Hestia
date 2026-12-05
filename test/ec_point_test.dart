import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hestia/services/crypto_service.dart';
import 'package:hestia/services/ec_point.dart';
import 'package:pointycastle/export.dart';
import 'package:shared_preferences/shared_preferences.dart';

final domain = ECDomainParameters('secp256r1');

Uint8List validKey() => (domain.G * BigInt.from(12345))!.getEncoded(false);

/// A real point with y changed: not on the curve any more.
Uint8List offCurveKey() => validKey()..[64] ^= 1;

void main() {
  test('accepts a point of the curve', () {
    expect(
      decodeP256PublicKey(domain.curve, validKey()).getEncoded(false),
      validKey(),
    );
  });

  test('rejects points off the curve, infinity and out-of-range values', () {
    for (final bytes in [
      offCurveKey(),
      Uint8List.fromList([0]),
      Uint8List.fromList([4, ...List.filled(64, 0)]),
      Uint8List.fromList([4, ...List.filled(64, 255)]),
      validKey().sublist(0, 33),
    ]) {
      expect(
        () => decodeP256PublicKey(domain.curve, bytes),
        throwsA(anything),
        reason: base64Encode(bytes),
      );
    }
  });

  test('nothing is encrypted for an invalid point', () async {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
    await expectLater(
      CryptoService.instance.encryptText(
        plaintext: 'hi',
        recipientPublicKeyBase64: base64Encode(offCurveKey()),
        messageId: 'm1',
      ),
      throwsArgumentError,
    );
  });
}
