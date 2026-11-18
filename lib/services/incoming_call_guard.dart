import 'package:flutter/foundation.dart';

import 'call_service.dart';

/// Watches CallService for the ringing dialog of one call and reports, once,
/// when that call stops ringing: the caller hung up or cancelled, the call
/// timed out, another device answered, or it was answered or declined here.
class IncomingCallGuard {
  final ValueListenable<CallState> state;
  final String? Function() currentIncomingCallId;
  final String callId;
  final VoidCallback onEnded;

  bool _ended = false;

  IncomingCallGuard({
    required this.state,
    required this.currentIncomingCallId,
    required this.callId,
    required this.onEnded,
  });

  bool get hasEnded => _ended;

  void start() => state.addListener(check);

  /// True while this call is the one that is ringing.
  bool get _stillRinging =>
      state.value == CallState.incoming && currentIncomingCallId() == callId;

  void check() {
    if (_ended || _stillRinging) {
      return;
    }
    _ended = true;
    onEnded();
  }

  void dispose() {
    state.removeListener(check);
    _ended = true;
  }
}
