import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'diagnostic_service.dart';

/// Records what happens to the account on this phone (how the app started,
/// what secure storage returned, who cleared the profile), never a secret.
///
/// Every event goes to logcat (tag flutter, prefix "[Auth]"), to the
/// diagnostic log when it is enabled, and to a short list kept in
/// SharedPreferences, so it can still be read after logcat has rolled over.
class AuthDiagnostics {
  static const _prefsKey = 'authDiagnosticsLog';
  static const _maxEntries = 80;

  static void event(String message) {
    final line = '${DateTime.now().toIso8601String()} $message';
    debugPrint('[Auth] $message');
    DiagnosticService.instance.log('auth $message');
    _persist(line);
  }

  static Future<void> _persist(String line) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final lines = prefs.getStringList(_prefsKey) ?? <String>[];
      lines.add(line);
      while (lines.length > _maxEntries) {
        lines.removeAt(0);
      }
      await prefs.setStringList(_prefsKey, lines);
    } catch (_) {
      // Diagnostics must never break the app.
    }
  }

  /// The last events kept on the phone.
  static Future<List<String>> recent() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getStringList(_prefsKey) ?? const <String>[];
  }

  /// Reads [key] and records the outcome without the value: ok, empty (null or
  /// ""), or exception with its type, plus how long it took. Exceptions are
  /// rethrown unchanged.
  static Future<String?> readSecure(
    FlutterSecureStorage storage,
    String key, {
    required String owner,
  }) async {
    final watch = Stopwatch()..start();
    try {
      final value = await storage.read(key: key);
      final result = value == null || value.isEmpty ? 'empty' : 'ok';
      event('secure read owner=$owner key=$key result=$result '
          '${result == 'ok' ? 'length=${value!.length} ' : ''}'
          'ms=${watch.elapsedMilliseconds}');
      return value;
    } catch (error) {
      event('secure read owner=$owner key=$key result=exception '
          'type=${error.runtimeType} ms=${watch.elapsedMilliseconds}');
      rethrow;
    }
  }

  /// [readSecure] with a few retries for a read that throws (the keystore can
  /// be busy right after boot or unlock). Returns normally only on ok/empty;
  /// after the last failed attempt the exception is rethrown. A throw is never
  /// treated as "empty".
  static Future<String?> readSecureRetrying(
    FlutterSecureStorage storage,
    String key, {
    required String owner,
    int attempts = 3,
  }) async {
    for (var attempt = 1;; attempt += 1) {
      try {
        return await readSecure(storage, key, owner: owner);
      } catch (_) {
        if (attempt >= attempts) {
          rethrow;
        }
        await Future<void>.delayed(Duration(milliseconds: 300 * attempt));
      }
    }
  }

  /// The first frames of the current stack, to see who called something.
  static String caller({int frames = 3}) {
    final lines = StackTrace.current
        .toString()
        .split('\n')
        .where((line) => line.trim().isNotEmpty)
        .skip(2)
        .take(frames)
        .map((line) => line.replaceFirst(RegExp(r'^#\d+\s+'), '').trim());
    return lines.join(' <- ');
  }
}
