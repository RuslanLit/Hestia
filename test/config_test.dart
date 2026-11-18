import 'package:flutter_test/flutter_test.dart';
import 'package:hestia/config.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  // The config is static state; reset it for every case.
  Future<void> use(String input) => AppConfig.setServerInput(input);

  setUp(() {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
  });

  void expectUrls({
    required String http,
    required String ws,
  }) {
    expect(AppConfig.httpUrl, http);
    expect(AppConfig.wsUrl, ws);
    expect(AppConfig.configUrl, '$http/api/config');
    expect(AppConfig.uploadBlobUrl, '$http/api/upload_blob');
    for (final url in [
      AppConfig.httpUrl,
      AppConfig.wsUrl,
      AppConfig.configUrl,
      AppConfig.uploadBlobUrl,
      ...AppConfig.uploadBlobUrls,
      AppConfig.downloadBlobUrl('abc'),
    ]) {
      expect(url, isNot(contains('?')), reason: url);
      expect(url, isNot(contains('#')), reason: url);
    }
  }

  group('server URLs', () {

    test('http with port', () async {
      await use('http://192.168.1.102:3000');
      expectUrls(http: 'http://192.168.1.102:3000', ws: 'ws://192.168.1.102:3000/ws');
      expect(AppConfig.host, '192.168.1.102:3000');
      expect(AppConfig.secure, isFalse);
    });

    test('bare host:port defaults to https', () async {
      await use('192.168.1.102:3000');
      expectUrls(http: 'https://192.168.1.102:3000', ws: 'wss://192.168.1.102:3000/ws');
      expect(AppConfig.secure, isTrue);
    });

    test('https host', () async {
      await use('https://example.org');
      expectUrls(http: 'https://example.org', ws: 'wss://example.org/ws');
    });

    test('wss with /ws path', () async {
      await use('wss://example.org/ws');
      expectUrls(http: 'https://example.org', ws: 'wss://example.org/ws');
      expect(AppConfig.serverInput, 'wss://example.org/ws');
    });

    test('trailing slash', () async {
      await use('https://example.org/');
      expectUrls(http: 'https://example.org', ws: 'wss://example.org/ws');
      expect(AppConfig.serverInput, 'https://example.org');
    });

    test('default server keeps its addresses', () async {
      await use('');
      expectUrls(
        http: 'https://hestiachat.site',
        ws: 'wss://hestiachat.site/ws',
      );
      expect(AppConfig.isUsingDefaultServer, isTrue);
    });

    test('server path announced by /api/config', () async {
      await use('http://192.168.1.102:3000');
      AppConfig.applyWebSocketPath('/ws');
      expectUrls(http: 'http://192.168.1.102:3000', ws: 'ws://192.168.1.102:3000/ws');
    });
  });
}
