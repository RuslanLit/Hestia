import 'dart:async';

// ─────────────────────────────────────────────────────────────────────────────
// IncomingCallDialog — shown as a full-screen overlay when a call arrives.
// Plays a ringtone while the dialog is open; stops on accept or reject.
//
// FIX: eliminated "BuildContext used across async gap" by:
//   1. Capturing Navigator reference BEFORE any await call.
//   2. Never touching context after await — only the pre-captured navigator.
//   3. Calling acceptCall() AFTER navigation, not before, so the CallScreen
//      is already in the stack when the WebRTC stream arrives.
// ─────────────────────────────────────────────────────────────────────────────
import 'package:flutter/material.dart';
import 'package:hestia/l10n/l10n.dart';
import 'package:hestia/services/call_service.dart';
import 'package:hestia/services/incoming_call_guard.dart';
import 'package:hestia/services/ringtone_player.dart';
import 'package:hestia/screens/call_screen.dart';
import 'package:hestia/widgets/ui_kit.dart';
import 'package:hestia/widgets/motion.dart';

class IncomingCallDialog extends StatefulWidget {
  final IncomingCallInfo info;

  /// Replaceable in tests.
  final RingtonePlayer? ringtone;

  const IncomingCallDialog({super.key, required this.info, this.ringtone});

  @override
  State<IncomingCallDialog> createState() => _IncomingCallDialogState();
}

class _IncomingCallDialogState extends State<IncomingCallDialog> {
  late final RingtonePlayer _ringtone =
      widget.ringtone ?? AssetRingtonePlayer();
  late final IncomingCallGuard _guard;

  // Set as soon as the user answers or declines, or the call ended by itself:
  // the state changes that follow must not close the dialog a second time.
  bool _closing = false;

  @override
  void initState() {
    super.initState();
    // The call notification keeps ringing until this ringtone is really
    // playing, so the melody does not stop and restart when the app takes over.
    unawaited(
      _ringtone.start().whenComplete(
            () => CallService.instance.cancelCallNotification(widget.info.callId),
          ),
    );
    _guard = IncomingCallGuard(
      state: CallService.instance.stateNotifier,
      currentIncomingCallId: () => CallService.instance.incomingCall?.callId,
      callId: widget.info.callId,
      onEnded: _onCallEnded,
    )..start();
    // The call may already be over by the time the dialog is on screen.
    WidgetsBinding.instance.addPostFrameCallback((_) => _guard.check());
  }

  Future<void> _stopRingtone() async {
    await _ringtone.stop();
  }

  /// The call stopped ringing without the user: the caller hung up or
  /// cancelled, it timed out, or another device answered. Silence it and
  /// close the dialog, but only if it is still the top route (never pop
  /// something that is on top of it).
  void _onCallEnded() {
    if (_closing) {
      return;
    }
    _closing = true;
    unawaited(_stopRingtone());
    if (!mounted) {
      return;
    }
    final route = ModalRoute.of(context);
    if (route != null && route.isCurrent) {
      Navigator.of(context).pop();
    }
  }

  @override
  void dispose() {
    _guard.dispose();
    unawaited(_ringtone.stop());
    unawaited(_ringtone.dispose());
    super.dispose();
  }

  // ── Reject ─────────────────────────────────────────────────────────────────
  void _onReject() {
    HestiaMotion.lightImpact();
    _closing = true;
    _stopRingtone();
    CallService.instance.rejectCall();
    Navigator.of(context).pop();
  }

  // ── Accept ─────────────────────────────────────────────────────────────────
  // KEY FIX:
  //   1. Capture navigator BEFORE any await (context is still valid here).
  //   2. Pop the dialog immediately — synchronously, no await needed.
  //   3. Push CallScreen onto the stack synchronously.
  //   4. Only THEN call acceptCall() so WebRTC initialises while
  //      CallScreen is already visible and listening for state changes.
  void _onAccept() {
    HestiaMotion.lightImpact();
    _closing = true;
    _stopRingtone();

    // Capture navigator reference synchronously — safe, no async gap yet
    final nav = Navigator.of(context);
    final nickname = widget.info.fromNickname;

    // Close the dialog (sync)
    nav.pop();

    // Open CallScreen (sync) — it is now in the stack before any await
    nav.push(HestiaMotion.route(
      (_) => CallScreen(peerNickname: nickname),
    ));

    // Start WebRTC AFTER navigation so CallScreen receives onStateChange events
    CallService.instance.acceptCall();
  }

  @override
  Widget build(BuildContext context) {
    return HestiaFadeScale(
      beginScale: 0.96,
      child: AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
        title: Text(
          context.l10n.incomingCall,
          textAlign: TextAlign.center,
        ),
        content: HestiaIncomingCallCard(
          callerName: widget.info.fromNickname,
          callType: widget.info.video
              ? context.l10n.videoCall
              : context.l10n.voiceCall,
          video: widget.info.video,
          framed: false,
          onAccept: _onAccept,
          onDecline: _onReject,
        ),
      ),
    );
  }
}
