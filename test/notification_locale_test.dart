import 'package:flutter_test/flutter_test.dart';
import 'package:hestia/services/locale_service.dart';

void main() {
  String resolve(String? saved, String system) =>
      LocaleService.resolveLanguageCode(saved: saved, system: system);

  test('a saved language wins over the system language', () {
    expect(resolve('ru', 'en'), 'ru');
    expect(resolve('de', 'uk'), 'de');
  });

  test('without a saved language the system language is used', () {
    for (final code in LocaleService.supportedLanguageCodes) {
      expect(resolve(null, code), code);
    }
  });

  test('unsupported languages fall back to English', () {
    expect(resolve(null, 'fr'), 'en');
    expect(resolve(null, ''), 'en');
    expect(resolve('fr', 'ja'), 'en');
  });

  test('an unsupported saved language still uses a supported system one', () {
    expect(resolve('fr', 'pl'), 'pl');
  });
}
