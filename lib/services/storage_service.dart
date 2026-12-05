// ─────────────────────────────────────────────────────────────────────────────
// StorageService — Local Storage Layer
// Wraps SharedPreferences. Single responsibility: persist identity.
// ─────────────────────────────────────────────────────────────────────────────

import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'auth_diagnostics.dart';
import 'peer_names.dart';
import '../models/models.dart';

class StorageService {
  static const _keyUserId = 'userId';
  static const _keyNickname = 'nickname';
  static const _keyAuthToken = 'authToken';
  static const _keyPublicKey = 'publicKey';
  static const _keyDeviceId = 'deviceId';
  static const _keyOnboardingSeen = 'onboardingSeen';
  static const _trustedPeerPrefix = 'trustedPeerPublicKey:';
  // First key ever seen for a contact (trust on first use). Separate from
  // _trustedPeerPrefix, which holds keys the user verified by fingerprint.
  static const _pinnedPeerPrefix = 'pinnedPeerPublicKey:';
  // resetOnError: false — flutter_secure_storage 10 wipes the stored values
  // when a read fails if this is left at its default (true). A failed read
  // must surface as an exception instead, and never erase the account.
  static const FlutterSecureStorage _secureStorage = FlutterSecureStorage(
    aOptions: AndroidOptions(resetOnError: false),
  );

  StorageService._();
  static final StorageService instance = StorageService._();

  late SharedPreferences _prefs;
  String? _authToken;
  String? _publicKey;

  Future<void> init() async {
    _prefs = await SharedPreferences.getInstance();
    secureReadFailed = false;
    try {
      _authToken = await _readSecureWithMigration(_keyAuthToken);
      _publicKey = await _readSecureWithMigration(_keyPublicKey);
    } catch (error) {
      // The read threw (not "empty"): the account is probably still there.
      // Keep everything, report it, and let the caller decide.
      secureReadFailed = true;
      _authToken = null;
      _publicKey = null;
      AuthDiagnostics.event(
        'StorageService.init: secure storage unreadable '
        '(${error.runtimeType}); account kept, not cleared',
      );
    }
  }

  /// True when the last [init] could not read the token because secure storage
  /// threw. The saved profile must then not be wiped.
  bool secureReadFailed = false;

  // Returns null if user has never registered
  UserProfile? loadProfile() {
    final userId = _prefs.getString(_keyUserId);
    final nickname = _prefs.getString(_keyNickname);
    if (userId == null || nickname == null) return null;
    return UserProfile(
      userId: userId,
      nickname: nickname,
      authToken: _authToken,
      publicKey: _publicKey,
    );
  }

  Future<void> saveProfile(UserProfile profile) async {
    await _prefs.setString(_keyUserId, profile.userId);
    await _prefs.setString(_keyNickname, profile.nickname);
    if (profile.authToken == null) {
      await _removeSecure(_keyAuthToken);
      _authToken = null;
    } else {
      await _writeSecure(_keyAuthToken, profile.authToken!);
      _authToken = profile.authToken;
    }
    if (profile.publicKey == null) {
      await _removeSecure(_keyPublicKey);
      _publicKey = null;
    } else {
      await _writeSecure(_keyPublicKey, profile.publicKey!);
      _publicKey = profile.publicKey;
    }
  }

  /// Wipes the account from this phone. [reason] says why; the caller is
  /// written to the diagnostics too, because this is the one thing that must
  /// never happen by accident.
  Future<void> clearProfile({required String reason}) async {
    AuthDiagnostics.event(
      'clearProfile reason=$reason caller=${AuthDiagnostics.caller()}',
    );
    await _prefs.remove(_keyUserId);
    await _prefs.remove(_keyNickname);
    await _removeSecure(_keyAuthToken);
    await _removeSecure(_keyPublicKey);
    _authToken = null;
    _publicKey = null;
    await PeerNames.clear();
  }

  bool get hasSeenOnboarding => _prefs.getBool(_keyOnboardingSeen) ?? false;

  Future<void> markOnboardingSeen() async {
    await _prefs.setBool(_keyOnboardingSeen, true);
  }

  Future<String> loadOrCreateDeviceId() async {
    final existing = _prefs.getString(_keyDeviceId);
    if (existing != null && existing.isNotEmpty) {
      return existing;
    }
    final next = DateTime.now().microsecondsSinceEpoch.toRadixString(16);
    await _prefs.setString(_keyDeviceId, next);
    return next;
  }

  String get deviceName {
    if (kIsWeb) {
      return 'Web device';
    }
    return '${defaultTargetPlatform.name} device';
  }

  String get platformName => kIsWeb ? 'web' : defaultTargetPlatform.name;

  String? loadTrustedPeerPublicKey(String peerUserId) {
    return _prefs.getString('$_trustedPeerPrefix$peerUserId');
  }

  Future<void> saveTrustedPeerPublicKey({
    required String peerUserId,
    required String publicKey,
  }) async {
    await _prefs.setString('$_trustedPeerPrefix$peerUserId', publicKey);
  }

  String? loadPinnedPeerPublicKey(String peerUserId) {
    return _prefs.getString('$_pinnedPeerPrefix$peerUserId');
  }

  Future<void> savePinnedPeerPublicKey({
    required String peerUserId,
    required String publicKey,
  }) async {
    await _prefs.setString('$_pinnedPeerPrefix$peerUserId', publicKey);
  }

  Future<void> removeTrustedPeerPublicKey(String peerUserId) async {
    await _prefs.remove('$_trustedPeerPrefix$peerUserId');
  }

  Map<String, String> exportTrustedPeerKeys() =>
      _exportPeerKeys(_trustedPeerPrefix);

  Map<String, String> exportPinnedPeerKeys() =>
      _exportPeerKeys(_pinnedPeerPrefix);

  Future<void> importTrustedPeerKeys(Map<String, dynamic> keys) =>
      _importPeerKeys(_trustedPeerPrefix, keys);

  Future<void> importPinnedPeerKeys(Map<String, dynamic> keys) =>
      _importPeerKeys(_pinnedPeerPrefix, keys);

  Map<String, String> _exportPeerKeys(String prefix) {
    final result = <String, String>{};
    for (final key in _prefs.getKeys()) {
      if (!key.startsWith(prefix)) {
        continue;
      }
      final peerUserId = key.substring(prefix.length);
      final publicKey = _prefs.getString(key);
      if (peerUserId.isNotEmpty && publicKey != null) {
        result[peerUserId] = publicKey;
      }
    }
    return result;
  }

  Future<void> _importPeerKeys(String prefix, Map<String, dynamic> keys) async {
    for (final entry in keys.entries) {
      final publicKey = entry.value;
      if (publicKey is String && publicKey.isNotEmpty) {
        await _prefs.setString('$prefix${entry.key}', publicKey);
      }
    }
  }

  Future<String?> _readSecureWithMigration(String key) async {
    final secureValue = await AuthDiagnostics.readSecureRetrying(
      _secureStorage,
      key,
      owner: 'StorageService',
    );
    if (secureValue != null && secureValue.isNotEmpty) {
      await _prefs.remove(key);
      return secureValue;
    }
    final legacyValue = _prefs.getString(key);
    if (legacyValue == null || legacyValue.isEmpty) {
      return null;
    }
    await _writeSecure(key, legacyValue);
    await _prefs.remove(key);
    return legacyValue;
  }

  Future<void> _writeSecure(String key, String value) =>
      _secureStorage.write(key: key, value: value);

  Future<void> _removeSecure(String key) async {
    await _secureStorage.delete(key: key);
    await _prefs.remove(key);
  }
}
