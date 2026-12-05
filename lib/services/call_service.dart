// ─────────────────────────────────────────────────────────────────────────────
// CallService — WebRTC signaling + peer connection
//
// Security note:
//   WebRTC encrypts all media automatically using DTLS-SRTP.
//   We do NOT encrypt manually — the standard handles it.
// ─────────────────────────────────────────────────────────────────────────────
import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';
import 'package:permission_handler/permission_handler.dart';

import 'call_accept_gate.dart';
import 'call_log.dart';
import 'diagnostic_service.dart';
import 'push_service.dart';

enum CallState { idle, calling, incoming, connected, ended }

class IncomingCallInfo {
  final String fromUserId;
  final String fromNickname;
  final String callId;
  final bool video;

  const IncomingCallInfo({
    required this.fromUserId,
    required this.fromNickname,
    required this.callId,
    required this.video,
  });
}

class CallService {
  CallService._();
  static final CallService instance = CallService._();

  void Function(Map<String, dynamic>)? sendSignal;

  CallState _state = CallState.idle;
  CallState get state => _state;

  IncomingCallInfo? incomingCall;
  String? _activeCallId;
  String? _remotePeerId;

  RTCPeerConnection? _pc;
  MediaStream? _localStream;
  final List<RTCIceCandidate> _pendingRemoteCandidates = [];
  bool _remoteDescriptionSet = false;
  Timer? _iceConnectionTimer;
  Timer? _iceDisconnectedTimer;
  bool _iceConnected = false;

  final RTCVideoRenderer _localRenderer = RTCVideoRenderer();
  // Remote audio renderer — routes incoming audio to the earpiece/speaker
  final RTCVideoRenderer _remoteRenderer = RTCVideoRenderer();
  bool _rendererInitialized = false;
  bool _videoEnabled = false;
  final ValueNotifier<List<String>> debugEvents = ValueNotifier<List<String>>(
    const [],
  );

  RTCVideoRenderer get localRenderer => _localRenderer;
  RTCVideoRenderer get remoteRenderer => _remoteRenderer;
  bool get isVideoEnabled => _videoEnabled;
  String get connectionState => _connectionState;
  String get iceConnectionState => _iceConnectionState;
  String get lastCallEventSent => _lastCallEventSent;
  String get lastCallEventReceived => _lastCallEventReceived;
  String get lastError => _lastError;
  int get localAudioTrackCount => _localAudioTrackCount;
  int get localVideoTrackCount => _localVideoTrackCount;
  int get remoteAudioTrackCount => _remoteAudioTrackCount;
  int get remoteVideoTrackCount => _remoteVideoTrackCount;

  // Public mute state + toggle so CallScreen doesn't touch _localStream
  bool _muted = false;
  bool get isMuted => _muted;
  String _connectionState = 'not_created';
  String _iceConnectionState = 'not_created';
  String _lastCallEventSent = 'none';
  String _lastCallEventReceived = 'none';
  String _lastError = 'none';
  int _localAudioTrackCount = 0;
  int _localVideoTrackCount = 0;
  int _remoteAudioTrackCount = 0;
  int _remoteVideoTrackCount = 0;

  void toggleMute() {
    _muted = !_muted;
    _localStream?.getAudioTracks().forEach((t) => t.enabled = !_muted);
  }

  /// Every listener (call screen, ringing dialog) hears each state change.
  /// A single callback would be overwritten by whoever registered last.
  final ValueNotifier<CallState> stateNotifier =
      ValueNotifier<CallState>(CallState.idle);

  /// How long an unanswered incoming call rings. The server keeps the offer
  /// for the same time (45 s), so after this nobody can answer it anyway.
  static const incomingRingTimeout = Duration(seconds: 45);
  Duration ringTimeout = incomingRingTimeout;
  Timer? _ringTimer;

  /// Replaceable in tests: both touch the notifications plugin.
  Future<void> Function(String callId) cancelCallNotification =
      FirebasePushService.cancelIncomingCallNotification;
  Future<void> Function(PushAction action) showMissedCall =
      FirebasePushService.dismissIncomingCall;
  void Function(IncomingCallInfo)? onIncomingCall;

  /// Called instead of [onIncomingCall] for a call the user already accepted
  /// from its notification: open the call screen and accept, do not ring.
  void Function(IncomingCallInfo)? onAutoAcceptCall;

  final CallAcceptGate _acceptGate = CallAcceptGate();

  final CallLogTracker _callLog = CallLogTracker();

  /// Called once for every finished call, to put it in the chat history.
  void Function(CallLogEntry)? onCallLogged;

  /// The microphone (and camera) of a call is open: from here until the call
  /// ends the app must keep running with the screen off or in the background
  /// (foreground service + ongoing notification).
  void Function()? onMediaReady;

  /// The call is over, however it ended.
  void Function()? onCallFinished;

  /// The user accepted [callId] from a notification but the offer has not
  /// arrived yet. [onFailed] runs if it never does, or the call is gone.
  void expectAutoAccept(String callId, {required VoidCallback onFailed}) {
    _acceptGate.expect(callId, onFailed: onFailed);
  }

  final CallAcceptGate _openGate = CallAcceptGate();

  /// The user opened a call notification (no accept): wait for the offer and
  /// ring in the app. [onFailed] runs if the call turns out to be gone.
  void expectCallOffer(String callId, {required VoidCallback onFailed}) {
    _openGate.expect(callId, onFailed: onFailed);
  }

  void cancelAutoAccept() {
    _acceptGate.cancel();
    _openGate.cancel();
  }

  /// Id of the call that is ringing or in progress.
  String? get currentCallId => incomingCall?.callId ?? _activeCallId;

  /// The other side of the call that is ringing or in progress.
  String? get currentPeerId => incomingCall?.fromUserId ?? _remotePeerId;

  String? get activeCallId => _activeCallId;
  void Function(String)? onError;

  static const _defaultIceServers = [
    {'urls': 'stun:stun.l.google.com:19302'},
    {'urls': 'stun:stun1.l.google.com:19302'},
  ];
  static const _defaultVideoWidth = 640;
  static const _defaultVideoHeight = 480;
  static const _defaultVideoFrameRate = 24;
  static const _defaultVideoMaxBitrateKbps = 700;
  /// How long the media connection may take AFTER the call was answered.
  Duration iceConnectionTimeout = const Duration(seconds: 25);

  /// How long an outgoing call rings before we give up. Same as the server's
  /// offer lifetime and the incoming-call timeout of the other phone.
  static const dialTimeoutDefault = Duration(seconds: 45);
  Duration dialTimeout = dialTimeoutDefault;
  Timer? _dialTimer;

  /// The other side knows about this call (the offer was sent, or we
  /// answered), so it must be told when we end it, whatever the reason.
  bool _peerKnowsCall = false;
  String? _endSentForCallId;

  /// Called when an outgoing call is not answered in time ("no answer", not
  /// an error).
  void Function()? onNoAnswer;

  /// Replaceable in tests: creating a peer connection needs native WebRTC.
  @visibleForTesting
  Future<void> Function({required bool isOffer, required bool video})?
      initPeerConnectionOverride;
  static const _iceDisconnectedGrace = Duration(seconds: 8);

  List<Map<String, dynamic>> _iceServers = List<Map<String, dynamic>>.from(
    _defaultIceServers,
  );
  bool _iceConfigHasTurn = false;
  int _videoWidth = _defaultVideoWidth;
  int _videoHeight = _defaultVideoHeight;
  int _videoFrameRate = _defaultVideoFrameRate;
  int _videoMaxBitrateKbps = _defaultVideoMaxBitrateKbps;

  void setIceServers(List<Map<String, dynamic>> iceServers) {
    final sanitized = iceServers
        .map(_sanitizeIceServer)
        .whereType<Map<String, dynamic>>()
        .toList();
    if (sanitized.isEmpty) {
      _iceServers = List<Map<String, dynamic>>.from(_defaultIceServers);
      _iceConfigHasTurn = false;
      _debug('ICE config fallback: using default STUN servers');
      return;
    }
    _iceServers = sanitized;
    _iceConfigHasTurn = _iceServers.any(_iceServerHasTurn);
    _debug(
      'ICE config loaded servers=${_iceServers.length} hasTurn=$_iceConfigHasTurn',
    );
  }

  void setMediaConfig(Map<String, dynamic> config) {
    final video = config['video'];
    if (video is! Map) {
      return;
    }
    _videoWidth = _boundedInt(video['width'], _defaultVideoWidth, 320, 1280);
    _videoHeight = _boundedInt(video['height'], _defaultVideoHeight, 240, 720);
    _videoFrameRate = _boundedInt(
      video['frameRate'],
      _defaultVideoFrameRate,
      15,
      30,
    );
    _videoMaxBitrateKbps = _positiveInt(
      video['maxBitrateKbps'],
      _defaultVideoMaxBitrateKbps,
    );
  }

  Map<String, dynamic> get _iceConfig => {
        'iceServers': [
          ..._iceServers,
        ],
        'iceTransportPolicy': 'all',
        'sdpSemantics': 'unified-plan',
      };

  // ── Outgoing call ─────────────────────────────────────────────────────────
  Future<void> startCall(String toUserId, String toNickname,
      {bool video = false}) async {
    if (_state != CallState.idle) return;
    _activeCallId = _generateId();
    _remotePeerId = toUserId;
    _videoEnabled = video;
    _peerKnowsCall = false;
    _endSentForCallId = null;
    _callLog.startOutgoing(
      callId: _activeCallId!,
      peerUserId: toUserId,
      peerNickname: toNickname,
      video: video,
    );
    _setState(CallState.calling);
    try {
      await _openPeerConnection(isOffer: true, video: video);
      _sendSignal({
        'type': 'call_offer_init',
        'callId': _activeCallId,
        'toUserId': toUserId,
        'video': video,
      });
      _peerKnowsCall = true;
      _startDialTimer();
      _debug('offer init sent video=$video');
    } catch (e) {
      _handleError('Failed to start call: $e');
    }
  }

  // ── Accept incoming call ──────────────────────────────────────────────────
  Future<void> acceptCall() async {
    if (_state != CallState.incoming || incomingCall == null) return;
    _activeCallId = incomingCall!.callId;
    _remotePeerId = incomingCall!.fromUserId;
    _videoEnabled = incomingCall!.video;
    _peerKnowsCall = true;
    _endSentForCallId = null;
    _setState(CallState.connected);
    try {
      await _openPeerConnection(isOffer: false, video: _videoEnabled);
      _sendSignal({
        'type': 'call_accepted',
        'callId': _activeCallId,
        'toUserId': _remotePeerId,
        'video': _videoEnabled,
      });
      // The call is answered: from now on the media connection has a deadline.
      _startIceConnectionTimer();
      _debug('call accepted sent video=$_videoEnabled');
    } catch (e) {
      _handleError('Failed to accept call: $e');
    }
  }

  // ── The only entry points for answering an incoming call ─────────────────
  // The call screen, the notification buttons and anything else go through
  // these. Asking again for the same callId (a double tap, the button and the
  // notification at once) does nothing.
  final Set<String> _answeredIncoming = <String>{};

  Future<void> acceptIncoming(String callId) async {
    if (_state != CallState.incoming || incomingCall?.callId != callId) return;
    if (!_answeredIncoming.add(callId)) return;
    await acceptCall();
  }

  void rejectIncoming(String callId) {
    if (_state != CallState.incoming || incomingCall?.callId != callId) return;
    if (!_answeredIncoming.add(callId)) return;
    rejectCall();
  }

  // ── Reject incoming call ──────────────────────────────────────────────────
  void rejectCall() {
    if (_state != CallState.incoming || incomingCall == null) return;
    _sendSignal({
      'type': 'call_rejected',
      'callId': incomingCall!.callId,
      'toUserId': incomingCall!.fromUserId,
    });
    _reset(CallEnd.rejectedByMe);
  }

  // ── End active call ───────────────────────────────────────────────────────
  void endCall() {
    _sendCallEnded();
    _reset(CallEnd.localHangup);
  }

  /// Tells the other side the call is over, once per call and only if it
  /// knows about the call. Without this a phone keeps ringing (or talking to
  /// nobody) until its own timeout when we give up first.
  void _sendCallEnded({String? reason}) {
    final callId = _activeCallId;
    final peer = _remotePeerId;
    if (!_peerKnowsCall ||
        callId == null ||
        peer == null ||
        _endSentForCallId == callId) {
      return;
    }
    _endSentForCallId = callId;
    _sendSignal({
      'type': 'call_ended',
      'callId': callId,
      'toUserId': peer,
      if (reason != null) 'reason': reason,
    });
  }

  void _startDialTimer() {
    _dialTimer?.cancel();
    _dialTimer = Timer(dialTimeout, () {
      if (_state != CallState.calling) {
        return;
      }
      _debug('no answer after ${dialTimeout.inSeconds}s');
      _sendCallEnded(reason: 'timeout');
      onNoAnswer?.call();
      _reset(CallEnd.localHangup);
    });
  }

  // ── Handle signaling messages from WebSocket ──────────────────────────────
  Future<void> handleSignal(Map<String, dynamic> msg) async {
    final type = msg['type'] as String? ?? '';
    _lastCallEventReceived = _safeCallEvent(msg);
    DiagnosticService.instance.log('call received $_lastCallEventReceived');
    if (kDebugMode) {
      debugPrint('[CallService] handleSignal: $type');
    }

    switch (type) {
      case 'call_offer_init':
        if (_state == CallState.incoming &&
            incomingCall?.callId == msg['callId']) {
          // The same offer arrived twice: once over the socket and once more
          // via get_call_offer after the user tapped the call notification.
          // It is not a second call, so it must not be rejected.
          return;
        }
        if (_state != CallState.idle) {
          _sendSignal({
            'type': 'call_rejected',
            'callId': msg['callId'],
            'toUserId': msg['fromUserId'],
          });
          return;
        }
        incomingCall = IncomingCallInfo(
          fromUserId: msg['fromUserId'] as String,
          fromNickname: msg['fromNickname'] as String? ?? '?',
          callId: msg['callId'] as String,
          video: msg['video'] as bool? ?? false,
        );
        _callLog.startIncoming(
          callId: incomingCall!.callId,
          peerUserId: incomingCall!.fromUserId,
          peerNickname: incomingCall!.fromNickname,
          video: incomingCall!.video,
        );
        _setState(CallState.incoming);
        _openGate.consume(incomingCall!.callId);
        if (_acceptGate.consume(incomingCall!.callId)) {
          onAutoAcceptCall?.call(incomingCall!);
        } else {
          onIncomingCall?.call(incomingCall!);
        }
        break;

      case 'call_accepted':
        if (_state != CallState.calling) return;
        _setState(CallState.connected);
        // Answered: the media connection has a deadline from now on, not
        // while the phone was still ringing.
        _startIceConnectionTimer();
        await _createAndSendOffer();
        break;

      case 'call_sdp_offer':
        if (_pc == null) return;
        final sdp = msg['sdp'] as String;
        await _pc!.setRemoteDescription(RTCSessionDescription(sdp, 'offer'));
        _remoteDescriptionSet = true;
        _debug('offer received/set');
        await _flushPendingRemoteCandidates();
        final answer = await _pc!.createAnswer();
        await _pc!.setLocalDescription(answer);
        _sendSignal({
          'type': 'call_sdp_answer',
          'callId': _activeCallId,
          'toUserId': _remotePeerId,
          'sdp': answer.sdp,
        });
        _debug('answer created/sent');
        break;

      case 'call_sdp_answer':
        if (_pc == null) return;
        await _pc!.setRemoteDescription(
            RTCSessionDescription(msg['sdp'] as String, 'answer'));
        _remoteDescriptionSet = true;
        _debug('answer received/set');
        await _flushPendingRemoteCandidates();
        await _applyVideoSenderBitrate();
        break;

      case 'call_ice':
        if (_pc == null) return;
        await _addRemoteCandidate(RTCIceCandidate(
          msg['candidate'] as String,
          msg['sdpMid'] as String? ?? '',
          (msg['sdpMLineIndex'] as num?)?.toInt() ?? 0,
        ));
        break;

      case 'call_handled_elsewhere':
        // Another device of this account answered or declined the call that
        // is ringing here. Stop ringing; it is not a missed call.
        final ringingHere = _state == CallState.incoming ? incomingCall : null;
        if (ringingHere != null && ringingHere.callId == msg['callId']) {
          _callLog.finish(CallEnd.rejectedByMe);
          _reset(CallEnd.rejectedByMe);
        }
        break;

      case 'call_rejected':
        onError?.call('Call was rejected');
        _reset(CallEnd.rejectedByRemote);
        break;

      case 'call_ended':
        _acceptGate.fail(msg['callId'] as String?);
        _openGate.fail(msg['callId'] as String?);
        final ringing = _state == CallState.incoming ? incomingCall : null;
        if (ringing != null && ringing.callId == msg['callId']) {
          // Hung up before we answered: stop a ringing push notification, if
          // one is showing, and leave a "missed call" notification.
          unawaited(showMissedCall(PushAction(
            type: PushActionType.callCancelled,
            requestId: ringing.callId,
            fromUserId: ringing.fromUserId,
            fromUsername: ringing.fromNickname,
          )));
        }
        _reset(CallEnd.remoteHangup);
        break;

      case 'call_unavailable':
        final gone = msg['callId'] as String?;
        final waiting = _acceptGate.pendingCallId ?? _openGate.pendingCallId;
        if (waiting != null && (gone == null || gone == waiting)) {
          // The user is waiting for a call that is already gone: whoever
          // started waiting explains it, no generic error on top.
          _acceptGate.fail();
          _openGate.fail();
          break;
        }
        onError?.call(msg['message'] as String? ?? 'User is unavailable');
        _reset(CallEnd.unavailable);
        break;
    }
  }

  // ── Internal ──────────────────────────────────────────────────────────────
  Future<void> _openPeerConnection({
    required bool isOffer,
    required bool video,
  }) =>
      (initPeerConnectionOverride ?? _initPeerConnection)(
        isOffer: isOffer,
        video: video,
      );

  Future<void> _initPeerConnection(
      {required bool isOffer, required bool video}) async {
    await _closePeerConnection();
    _muted = false;

    // Initialise the renderer once — it routes remote audio to the speaker
    if (!_rendererInitialized) {
      await _localRenderer.initialize();
      await _remoteRenderer.initialize();
      _rendererInitialized = true;
    }

    await _ensureMediaPermissions(video: video);
    await _enableAudioOutput();
    _iceConfigHasTurn = _iceServers.any(_iceServerHasTurn);
    _debug(
      'creating peer connection iceServers=${_iceServers.length} hasTurn=$_iceConfigHasTurn',
    );
    _pc = await createPeerConnection(_iceConfig);
    _connectionState = 'created';
    _iceConnectionState = 'created';
    _iceConnected = false;
    _remoteDescriptionSet = false;
    _pendingRemoteCandidates.clear();

    // Capture local microphone with noise/echo cancellation
    _localStream = await navigator.mediaDevices.getUserMedia({
      'audio': {
        'echoCancellation': true,
        'noiseSuppression': true,
        'autoGainControl': true,
      },
      'video': video
          ? {
              'facingMode': 'user',
              'width': {'ideal': _videoWidth, 'max': _videoWidth},
              'height': {'ideal': _videoHeight, 'max': _videoHeight},
              'frameRate': {'ideal': _videoFrameRate, 'max': _videoFrameRate},
            }
          : false,
    });

    _localRenderer.srcObject = _localStream;
    final localAudioTracks = _localStream!.getAudioTracks();
    final localVideoTracks = _localStream!.getVideoTracks();
    _localAudioTrackCount = localAudioTracks.length;
    _localVideoTrackCount = localVideoTracks.length;
    for (final track in localAudioTracks) {
      track.enabled = true;
    }
    for (final track in localVideoTracks) {
      track.enabled = true;
    }
    _debug('local stream created');
    onMediaReady?.call();
    _debug('audio tracks count=${localAudioTracks.length}');
    _debug('video tracks count=${localVideoTracks.length}');

    for (final track in _localStream!.getTracks()) {
      await _pc!.addTrack(track, _localStream!);
      _debug('local ${track.kind} track added enabled=${track.enabled}');
    }

    // KEY FIX: receive remote audio and route it to the device speaker.
    // Without this handler Android never plays the incoming audio stream.
    _pc!.onTrack = (RTCTrackEvent event) {
      if (kDebugMode) {
        debugPrint('[CallService] onTrack: ${event.track.kind}');
      }
      event.track.enabled = true;
      if (event.streams.isNotEmpty) {
        _remoteRenderer.srcObject = event.streams[0];
        _debug('remote stream received');
        final remoteAudioTracks = event.streams[0].getAudioTracks();
        final remoteVideoTracks = event.streams[0].getVideoTracks();
        _remoteAudioTrackCount = remoteAudioTracks.length;
        _remoteVideoTrackCount = remoteVideoTracks.length;
        _debug('remote audio tracks count=${remoteAudioTracks.length}');
        _debug('remote video tracks count=${remoteVideoTracks.length}');
        for (final track in remoteAudioTracks) {
          track.enabled = true;
          _debug('remote audio track enabled=${track.enabled}');
        }
      } else if (kDebugMode) {
        debugPrint('[CallService] onTrack without stream');
      }
    };

    _pc!.onIceCandidate = (candidate) {
      if (candidate.candidate == null) return;
      _sendSignal({
        'type': 'call_ice',
        'callId': _activeCallId,
        'toUserId': _remotePeerId,
        'candidate': candidate.candidate,
        'sdpMid': candidate.sdpMid,
        'sdpMLineIndex': candidate.sdpMLineIndex,
      });
      _debug('ICE candidate sent mid=${candidate.sdpMid ?? ''}');
    };

    _pc!.onConnectionState = (s) {
      if (kDebugMode) {
        debugPrint('[CallService] PC state: $s');
      }
      _connectionState = s.name;
      _debug('connectionState=$s');
      if (s == RTCPeerConnectionState.RTCPeerConnectionStateConnected) {
        _markIceConnected();
      } else if (s == RTCPeerConnectionState.RTCPeerConnectionStateFailed) {
        _failActiveCall(_callConnectionFailedMessage());
      } else if (s == RTCPeerConnectionState.RTCPeerConnectionStateDisconnected) {
        _startIceDisconnectedTimer();
      } else if (s == RTCPeerConnectionState.RTCPeerConnectionStateClosed) {
        _cancelIceTimers();
      }
    };
    _pc!.onIceConnectionState = (s) {
      _iceConnectionState = s.name;
      _debug('iceConnectionState=$s');
      switch (s) {
        case RTCIceConnectionState.RTCIceConnectionStateChecking:
          _startIceConnectionTimer();
          break;
        case RTCIceConnectionState.RTCIceConnectionStateConnected:
        case RTCIceConnectionState.RTCIceConnectionStateCompleted:
          _markIceConnected();
          break;
        case RTCIceConnectionState.RTCIceConnectionStateDisconnected:
          _startIceDisconnectedTimer();
          break;
        case RTCIceConnectionState.RTCIceConnectionStateFailed:
          _failActiveCall(_callConnectionFailedMessage());
          break;
        case RTCIceConnectionState.RTCIceConnectionStateClosed:
          _cancelIceTimers();
          break;
        case RTCIceConnectionState.RTCIceConnectionStateNew:
        case RTCIceConnectionState.RTCIceConnectionStateCount:
          break;
      }
    };
    _pc!.onIceGatheringState = (s) {
      _debug('iceGatheringState=$s');
    };
  }

  Future<void> _createAndSendOffer() async {
    if (_pc == null) return;
    final offer = await _pc!.createOffer({
      'offerToReceiveAudio': true,
      'offerToReceiveVideo': _videoEnabled,
    });
    await _pc!.setLocalDescription(offer);
    await _applyVideoSenderBitrate();
    _sendSignal({
      'type': 'call_sdp_offer',
      'callId': _activeCallId,
      'toUserId': _remotePeerId,
      'sdp': offer.sdp,
    });
    _debug('offer created/sent');
  }

  void _reset([CallEnd reason = CallEnd.error]) {
    final ringing = _state == CallState.incoming ? incomingCall : null;
    if (ringing != null) {
      // However the ringing ended (hang-up, reject, error, timeout), its
      // notification and sound must not outlive it.
      unawaited(cancelCallNotification(ringing.callId));
    }
    onCallFinished?.call();
    final logged = _callLog.finish(reason);
    if (logged != null) {
      onCallLogged?.call(logged);
    }
    _cancelIceTimers();
    if (_rendererInitialized) {
      _localRenderer.srcObject = null;
      _remoteRenderer.srcObject = null;
    }
    unawaited(_closePeerConnection());
    _pendingRemoteCandidates.clear();
    _remoteDescriptionSet = false;
    _connectionState = 'not_created';
    _iceConnectionState = 'not_created';
    _iceConnected = false;
    _localAudioTrackCount = 0;
    _localVideoTrackCount = 0;
    _remoteAudioTrackCount = 0;
    _remoteVideoTrackCount = 0;
    _activeCallId = null;
    _remotePeerId = null;
    _peerKnowsCall = false;
    _endSentForCallId = null;
    incomingCall = null;
    _muted = false;
    _videoEnabled = false;
    _setState(CallState.idle);
  }

  void _setState(CallState s) {
    _state = s;
    if (s == CallState.incoming) {
      _startRingTimer();
    } else {
      _ringTimer?.cancel();
      _ringTimer = null;
    }
    if (s != CallState.calling) {
      _dialTimer?.cancel();
      _dialTimer = null;
    }
    stateNotifier.value = s;
  }

  /// Nobody answered in time: stop ringing, drop the call locally, and leave
  /// a missed-call entry and notification, as if the caller had hung up.
  void _startRingTimer() {
    _ringTimer?.cancel();
    _ringTimer = Timer(ringTimeout, () {
      final ringing = _state == CallState.incoming ? incomingCall : null;
      if (ringing == null) {
        return;
      }
      _debug('incoming call ${ringing.callId} timed out');
      unawaited(showMissedCall(PushAction(
        type: PushActionType.callCancelled,
        requestId: ringing.callId,
        fromUserId: ringing.fromUserId,
        fromUsername: ringing.fromNickname,
      )));
      _reset(CallEnd.remoteHangup);
    });
  }

  void _handleError(String msg) {
    _lastError = msg;
    DiagnosticService.instance.log('call error $msg');
    if (kDebugMode) {
      debugPrint('[CallService] ERROR: $msg');
    }
    onError?.call(msg);
    _sendCallEnded(reason: 'error');
    _reset();
  }

  @visibleForTesting
  void debugFailActiveCall(String message) => _failActiveCall(message);

  void _failActiveCall(String message) {
    if (_state == CallState.idle || _state == CallState.ended) {
      return;
    }
    _handleError(message);
  }

  String _callConnectionFailedMessage() => _iceConfigHasTurn
      ? 'Call connection failed. Please check network or server TURN configuration.'
      : 'Call connection failed. Network may block peer-to-peer calls.';

  void _startIceConnectionTimer() {
    if (_iceConnected || _state == CallState.idle || _state == CallState.ended) {
      return;
    }
    _iceConnectionTimer?.cancel();
    _iceConnectionTimer = Timer(iceConnectionTimeout, () {
      if (_iceConnected || _state != CallState.connected) {
        return;
      }
      _debug(
        'ICE connection timeout after ${iceConnectionTimeout.inSeconds}s; TURN server may be required',
      );
      _failActiveCall(_callConnectionFailedMessage());
    });
  }

  void _startIceDisconnectedTimer() {
    if (_state == CallState.idle || _state == CallState.ended) {
      return;
    }
    _iceDisconnectedTimer?.cancel();
    _iceDisconnectedTimer = Timer(_iceDisconnectedGrace, () {
      if (_pc == null) {
        return;
      }
      _debug(
        'ICE disconnected for ${_iceDisconnectedGrace.inSeconds}s; ending call',
      );
      _failActiveCall(_callConnectionFailedMessage());
    });
  }

  @visibleForTesting
  void debugMarkIceConnected() => _markIceConnected();

  void _markIceConnected() {
    _callLog.markConnected();
    _iceConnected = true;
    _iceConnectionTimer?.cancel();
    _iceConnectionTimer = null;
    _iceDisconnectedTimer?.cancel();
    _iceDisconnectedTimer = null;
  }

  void _cancelIceTimers() {
    _iceConnectionTimer?.cancel();
    _iceConnectionTimer = null;
    _iceDisconnectedTimer?.cancel();
    _iceDisconnectedTimer = null;
  }

  String _generateId() =>
      DateTime.now().microsecondsSinceEpoch.toRadixString(16);

  int _positiveInt(Object? value, int fallback) {
    final parsed = value is num ? value.toInt() : int.tryParse('$value');
    return parsed != null && parsed > 0 ? parsed : fallback;
  }

  int _boundedInt(Object? value, int fallback, int min, int max) {
    final parsed = _positiveInt(value, fallback);
    return parsed.clamp(min, max).toInt();
  }

  Future<void> _ensureMediaPermissions({required bool video}) async {
    final microphone = await Permission.microphone.request();
    if (!microphone.isGranted) {
      throw Exception('Microphone permission is required for calls.');
    }
    if (video) {
      final camera = await Permission.camera.request();
      if (!camera.isGranted) {
        throw Exception('Camera permission is required for video calls.');
      }
    }
  }

  Future<void> _enableAudioOutput() async {
    try {
      await Helper.setSpeakerphoneOn(true);
      _debug('speaker output enabled');
    } catch (error) {
      _debug('speaker output unchanged: $error');
    }
  }

  Future<void> _closePeerConnection() async {
    _cancelIceTimers();
    final stream = _localStream;
    _localStream = null;
    if (stream != null) {
      for (final track in stream.getTracks()) {
        track.stop();
      }
      await stream.dispose();
    }
    final pc = _pc;
    _pc = null;
    if (pc != null) {
      await pc.close();
      await pc.dispose();
    }
  }

  void _debug(String message) {
    final stamp = DateTime.now().toIso8601String().substring(11, 19);
    final entry = '$stamp $message';
    if (kDebugMode) {
      debugPrint('[CallService] $message');
    }
    DiagnosticService.instance.log('webrtc $message');
    final next = [...debugEvents.value, entry];
    debugEvents.value = next.length > 12 ? next.sublist(next.length - 12) : next;
  }

  void _sendSignal(Map<String, dynamic> message) {
    _lastCallEventSent = _safeCallEvent(message);
    DiagnosticService.instance.log('call sent $_lastCallEventSent');
    sendSignal?.call(message);
  }

  String _safeCallEvent(Map<String, dynamic> message) {
    final type = message['type']?.toString() ?? 'unknown';
    final callId = message['callId']?.toString() ?? '';
    final peer = message['toUserId']?.toString() ??
        message['fromUserId']?.toString() ??
        '';
    return [
      type,
      if (callId.isNotEmpty) 'callId=${_short(callId)}',
      if (peer.isNotEmpty) 'peer=${_short(peer)}',
    ].join(' ');
  }

  String _short(String value) =>
      value.length <= 8 ? value : '${value.substring(0, 8)}...';

  Map<String, dynamic>? _sanitizeIceServer(Map<String, dynamic> server) {
    final urls = server['urls'];
    if (!_validIceUrls(urls)) {
      return null;
    }
    final sanitized = <String, dynamic>{'urls': urls};
    final username = server['username'];
    final credential = server['credential'];
    if (username is String && username.isNotEmpty) {
      sanitized['username'] = username;
    }
    if (credential is String && credential.isNotEmpty) {
      sanitized['credential'] = credential;
    }
    return sanitized;
  }

  bool _validIceUrls(Object? urls) {
    if (urls is String) {
      return _validIceUrl(urls);
    }
    if (urls is List) {
      return urls.isNotEmpty && urls.every((url) => _validIceUrl(url));
    }
    return false;
  }

  bool _validIceUrl(Object? url) {
    if (url is! String || url.trim().isEmpty) {
      return false;
    }
    final lower = url.toLowerCase();
    return lower.startsWith('stun:') ||
        lower.startsWith('turn:') ||
        lower.startsWith('turns:');
  }

  bool _iceServerHasTurn(Map<String, dynamic> server) {
    final urls = server['urls'];
    if (urls is String) {
      return _urlIsTurn(urls);
    }
    if (urls is List) {
      return urls.any(_urlIsTurn);
    }
    return false;
  }

  bool _urlIsTurn(Object? url) {
    if (url is! String) {
      return false;
    }
    final lower = url.toLowerCase();
    return lower.startsWith('turn:') || lower.startsWith('turns:');
  }

  Future<void> _applyVideoSenderBitrate() async {
    if (_pc == null || !_videoEnabled) {
      return;
    }
    for (final sender in await _pc!.getSenders()) {
      if (sender.track?.kind != 'video') {
        continue;
      }
      final parameters = sender.parameters;
      final encodings = parameters.encodings;
      if (encodings == null || encodings.isEmpty) {
        parameters.encodings = [
          RTCRtpEncoding(maxBitrate: _videoMaxBitrateKbps * 1000),
        ];
      } else {
        for (final encoding in encodings) {
          encoding.maxBitrate = _videoMaxBitrateKbps * 1000;
        }
      }
      await sender.setParameters(parameters);
    }
  }

  Future<void> _addRemoteCandidate(RTCIceCandidate candidate) async {
    if (_pc == null) {
      return;
    }
    _debug('ICE candidate received mid=${candidate.sdpMid}');
    if (!_remoteDescriptionSet) {
      _pendingRemoteCandidates.add(candidate);
      _debug('ICE candidate queued before remoteDescription');
      if (kDebugMode) {
        debugPrint('[CallService] queued ICE candidate before remote SDP');
      }
      return;
    }
    try {
      await _pc!.addCandidate(candidate);
      _debug('ICE candidate added mid=${candidate.sdpMid}');
    } catch (error) {
      if (kDebugMode) {
        debugPrint('[CallService] addIceCandidate failed: $error');
      }
      _debug('ICE candidate add failed: $error');
    }
  }

  Future<void> _flushPendingRemoteCandidates() async {
    if (_pc == null || !_remoteDescriptionSet) {
      return;
    }
    final candidates = List<RTCIceCandidate>.from(_pendingRemoteCandidates);
    _pendingRemoteCandidates.clear();
    for (final candidate in candidates) {
      await _addRemoteCandidate(candidate);
    }
  }
}
