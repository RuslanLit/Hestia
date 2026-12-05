import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

enum Freshness { fresh, replayed, tooOld, fromFuture }

/// Refuses a message or call signal that was already accepted, or whose
/// authenticated time is out of range: older than [maxAge] (longer than the
/// server keeps anything) or more than [maxAhead] in the future (clocks that
/// are somewhat wrong are tolerated). Ids older than [maxAge] can be forgotten
/// because the time check refuses them anyway.
class ReplayGuard {
  ReplayGuard._();
  static final ReplayGuard instance = ReplayGuard._();

  static const maxAge = Duration(days: 7);
  static const maxAhead = Duration(days: 1);
  static const _prefsKey = 'e2eSeenIds';

  Future<Freshness> check(
    String senderUserId,
    String id,
    int sentAt, {
    DateTime? now,
  }) async {
    final time = (now ?? DateTime.now()).millisecondsSinceEpoch;
    if (sentAt < time - maxAge.inMilliseconds) {
      return Freshness.tooOld;
    }
    if (sentAt > time + maxAhead.inMilliseconds) {
      return Freshness.fromFuture;
    }
    final seen = _read(await SharedPreferences.getInstance());
    return seen.containsKey('$senderUserId|$id')
        ? Freshness.replayed
        : Freshness.fresh;
  }

  /// Call once the message has been stored.
  Future<void> record(
    String senderUserId,
    String id,
    int sentAt, {
    DateTime? now,
  }) async {
    final prefs = await SharedPreferences.getInstance();
    final oldest =
        (now ?? DateTime.now()).millisecondsSinceEpoch - maxAge.inMilliseconds;
    final seen = _read(prefs);
    seen['$senderUserId|$id'] = sentAt;
    seen.removeWhere((_, time) => time < oldest);
    await prefs.setString(_prefsKey, jsonEncode(seen));
  }

  Map<String, int> _read(SharedPreferences prefs) {
    final raw = prefs.getString(_prefsKey);
    if (raw == null) {
      return {};
    }
    return Map<String, int>.from(jsonDecode(raw) as Map);
  }
}
