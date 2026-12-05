import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

/// Contact names for notifications. Pushes carry only user ids, so that
/// Google does not learn who is calling; the name is looked up on the phone.
/// Readable by the push isolate, which touches no account data.
class PeerNames {
  PeerNames._();

  static const _prefsKey = 'peerNames';

  static Future<void> save(Map<String, String> namesByUserId) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_prefsKey, jsonEncode(namesByUserId));
  }

  static Future<String?> nameFor(String userId) async {
    final prefs = await SharedPreferences.getInstance();
    // The app isolate may have written after this isolate cached the values.
    await prefs.reload();
    final raw = prefs.getString(_prefsKey);
    if (raw == null) {
      return null;
    }
    return (jsonDecode(raw) as Map)[userId] as String?;
  }

  static Future<void> clear() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_prefsKey);
  }
}
