import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Small bridge to MainActivity (android/.../MainActivity.kt).
class SystemChannel {
  static const _channel = MethodChannel('hestia/system');

  /// How the activity was started and whether the phone is locked:
  /// {action, keyguardLocked, interactive, fromHistory}. Null when there is no
  /// native side (web, desktop, a background isolate).
  static Future<Map<String, dynamic>?> launchInfo() async {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) {
      return null;
    }
    try {
      final result = await _channel.invokeMethod<Map<Object?, Object?>>(
        'launchInfo',
      );
      return result?.map((key, value) => MapEntry('$key', value));
    } catch (_) {
      return null;
    }
  }

  /// Keeps the screen on (true) or lets it sleep again (false).
  static Future<void> setKeepScreenOn(bool on) async {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) {
      return;
    }
    try {
      await _channel.invokeMethod<void>('setKeepScreenOn', {'on': on});
    } catch (_) {
      // Not worth failing a call over.
    }
  }
}
