import 'dart:async';

import 'package:flutter/foundation.dart';

/// Remembers that the user already accepted a call (from the notification) and
/// the offer for it has not arrived yet.
///
/// The notification only tells us the callId. The offer comes later over the
/// socket (get_call_offer), so without this the app would first show its own
/// ringing dialog for a call the user has just accepted.
class CallAcceptGate {
  String? _callId;
  Timer? _timer;
  VoidCallback? _onFailed;

  /// The call we are waiting for, if any.
  String? get pendingCallId => _callId;

  /// Waits for the offer of [callId]. [onFailed] runs once if [timeout] passes
  /// or [fail] is called for the same call. A newer call replaces an older one.
  void expect(
    String callId, {
    Duration timeout = const Duration(seconds: 15),
    required VoidCallback onFailed,
  }) {
    _clear();
    _callId = callId;
    _onFailed = onFailed;
    _timer = Timer(timeout, () => fail());
  }

  /// True, and stops waiting, if [callId] is the call we were waiting for.
  bool consume(String callId) {
    if (_callId != callId) {
      return false;
    }
    _clear();
    return true;
  }

  /// The call is gone (unavailable, cancelled, timed out). [callId] limits it
  /// to a specific call; null means whatever we are waiting for.
  void fail([String? callId]) {
    final pending = _callId;
    if (pending == null || (callId != null && callId != pending)) {
      return;
    }
    final callback = _onFailed;
    _clear();
    callback?.call();
  }

  void cancel() => _clear();

  void _clear() {
    _timer?.cancel();
    _timer = null;
    _callId = null;
    _onFailed = null;
  }
}
