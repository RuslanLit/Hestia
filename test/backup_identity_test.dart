import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hestia/services/crypto_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  test('a phone restored from a backup keeps the same public key', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
    final crypto = CryptoService.instance;
    final exported = await crypto.exportIdentityForBackup();

    // The new phone: empty storage, so it would generate another key.
    FlutterSecureStorage.setMockInitialValues({});
    await crypto.importIdentityFromBackup(exported);

    expect(await crypto.publicKeyBase64(), exported['publicKey']);
    expect(await crypto.exportIdentityForBackup(), exported);
  });
}
