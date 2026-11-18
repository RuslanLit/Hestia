import '../models/models.dart';

/// Why a call ended, as seen by [CallLogTracker].
enum CallEnd {
  /// We hung up (also: gave up before the other side answered).
  localHangup,

  /// The other side hung up or cancelled.
  remoteHangup,

  /// We rejected an incoming call.
  rejectedByMe,

  /// The other side rejected our call.
  rejectedByRemote,

  /// The call could not be placed (offline, server error).
  unavailable,

  /// Media or signaling failed.
  error,
}

/// A finished call, ready to be stored in the chat history.
class CallLogEntry {
  final String callId;
  final String peerUserId;
  final String peerNickname;
  final DateTime startedAt;
  final CallRecord record;

  const CallLogEntry({
    required this.callId,
    required this.peerUserId,
    required this.peerNickname,
    required this.startedAt,
    required this.record,
  });
}

/// Follows one call from start to end and turns it into a [CallLogEntry].
/// Pure logic (no WebRTC, no UI) so it can be tested.
class CallLogTracker {
  String? _callId;
  String _peerUserId = '';
  String _peerNickname = '';
  bool _outgoing = false;
  bool _video = false;
  DateTime? _startedAt;
  DateTime? _connectedAt;

  bool get isTracking => _callId != null;

  void startOutgoing({
    required String callId,
    required String peerUserId,
    required String peerNickname,
    required bool video,
    DateTime? now,
  }) =>
      _start(callId, peerUserId, peerNickname, true, video, now);

  void startIncoming({
    required String callId,
    required String peerUserId,
    required String peerNickname,
    required bool video,
    DateTime? now,
  }) =>
      _start(callId, peerUserId, peerNickname, false, video, now);

  void _start(
    String callId,
    String peerUserId,
    String peerNickname,
    bool outgoing,
    bool video,
    DateTime? now,
  ) {
    _callId = callId;
    _peerUserId = peerUserId;
    _peerNickname = peerNickname;
    _outgoing = outgoing;
    _video = video;
    _startedAt = now ?? DateTime.now();
    _connectedAt = null;
  }

  /// Media is flowing: the talk time starts now (first call wins).
  void markConnected({DateTime? now}) {
    if (_callId == null) {
      return;
    }
    _connectedAt ??= now ?? DateTime.now();
  }

  /// The call is over. Returns the entry to store, or null if nothing was
  /// being tracked (the call was already finished).
  CallLogEntry? finish(CallEnd reason, {DateTime? now}) {
    final callId = _callId;
    if (callId == null) {
      return null;
    }
    final end = now ?? DateTime.now();
    final connectedAt = _connectedAt;
    final CallOutcome outcome;
    var seconds = 0;
    if (connectedAt != null) {
      outcome = CallOutcome.completed;
      seconds = end.difference(connectedAt).inSeconds;
      if (seconds < 0) {
        seconds = 0;
      }
    } else if (reason == CallEnd.rejectedByMe ||
        reason == CallEnd.rejectedByRemote) {
      outcome = CallOutcome.declined;
    } else {
      outcome = _outgoing ? CallOutcome.canceled : CallOutcome.missed;
    }
    final entry = CallLogEntry(
      callId: callId,
      peerUserId: _peerUserId,
      peerNickname: _peerNickname,
      startedAt: _startedAt ?? end,
      record: CallRecord(
        outgoing: _outgoing,
        video: _video,
        outcome: outcome,
        durationSeconds: seconds,
      ),
    );
    _callId = null;
    _connectedAt = null;
    _startedAt = null;
    return entry;
  }
}

/// "2:31", or "1:02:03" for calls over an hour.
String formatCallDuration(int seconds) {
  final safe = seconds < 0 ? 0 : seconds;
  final hours = safe ~/ 3600;
  final minutes = (safe % 3600) ~/ 60;
  final secs = safe % 60;
  final ss = secs.toString().padLeft(2, '0');
  if (hours > 0) {
    return '$hours:${minutes.toString().padLeft(2, '0')}:$ss';
  }
  return '$minutes:$ss';
}
