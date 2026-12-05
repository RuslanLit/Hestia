import 'dart:async';
import 'dart:convert';
import 'dart:ui';

import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../l10n/app_localizations.dart';
import '../l10n/l10n.dart';
import '../build_info.dart';
import 'auth_diagnostics.dart';
import 'peer_names.dart';
import 'background_call_reject.dart';
import 'call_action_bridge.dart';
import 'locale_service.dart';
import 'storage_service.dart';
import 'token_retry.dart';

enum PushProvider {
  fcm,
}

enum PushActionType {
  message,
  contactRequest,
  // The call notification was opened (tapped, or its full-screen intent
  // fired). Show the ringing screen; do NOT accept.
  incomingCall,
  // The "Accept" button of the call notification.
  acceptCall,
  rejectCall,
  // The caller hung up before the call was answered.
  callCancelled,
  // The "End call" button of the ongoing-call notification.
  endCall,
}

class PushAction {
  final PushActionType type;
  final String? messageId;
  final String? requestId;
  final String? fromUserId;
  final String? fromUsername;
  final bool video;

  const PushAction({
    required this.type,
    this.messageId,
    this.requestId,
    this.fromUserId,
    this.fromUsername,
    this.video = false,
  });

  factory PushAction.fromJson(Map<String, dynamic> json) {
    final rawType = json['type'] as String? ?? '';
    return PushAction(
      type: switch (rawType) {
        'contact_request' => PushActionType.contactRequest,
        'incoming_call' => PushActionType.incomingCall,
        'accept_call' => PushActionType.acceptCall,
        'reject_call' => PushActionType.rejectCall,
        'call_cancelled' => PushActionType.callCancelled,
        'end_call' => PushActionType.endCall,
        _ => PushActionType.message,
      },
      messageId: json['messageId'] as String?,
      requestId: json['requestId'] as String?,
      fromUserId: json['fromUserId'] as String?,
      fromUsername: json['fromUsername'] as String?,
      video: json['video'] as bool? ?? json['callType'] == 'video',
    );
  }

  Map<String, dynamic> toJson() => {
        'type': switch (type) {
          PushActionType.message => 'message',
          PushActionType.contactRequest => 'contact_request',
          PushActionType.incomingCall => 'incoming_call',
          PushActionType.acceptCall => 'accept_call',
          PushActionType.rejectCall => 'reject_call',
          PushActionType.callCancelled => 'call_cancelled',
          PushActionType.endCall => 'end_call',
        },
        if (messageId != null) 'messageId': messageId,
        if (requestId != null) 'requestId': requestId,
        if (fromUserId != null) 'fromUserId': fromUserId,
        if (fromUsername != null) 'fromUsername': fromUsername,
        if (type == PushActionType.incomingCall ||
            type == PushActionType.acceptCall)
          'callType': video ? 'video' : 'audio',
      };
}

@pragma('vm:entry-point')
Future<void> hestiaFirebaseMessagingBackgroundHandler(
  RemoteMessage message,
) async {
  try {
    await Firebase.initializeApp();
  } catch (_) {
    // The app must remain usable even if Firebase is not configured.
  }
  // This isolate shows notifications only; it reads no account data (no
  // secure storage, no token, no key).
  AuthDiagnostics.event(
    'fcm background isolate: message type=${message.data['type']} '
    '(reads no secure storage)',
  );
  await FirebasePushService.storePendingRemoteMessage(message);
  await FirebasePushService.showNotificationForRemoteMessage(message);
}

@pragma('vm:entry-point')
void hestiaNotificationBackgroundHandler(NotificationResponse response) {
  final action = FirebasePushService.actionFromNotificationResponse(response);
  AuthDiagnostics.event(
    'notification response (callback isolate): actionId=${response.actionId} '
    'type=${action?.type.name}',
  );
  if (action == null) {
    return;
  }
  // This isolate cannot reach CallService. A running app listens on a port:
  // hand the action to it. Otherwise (app not running) do what can be done
  // here: reject a call over a short socket, and keep the action for the app.
  if (CallActionBridge.forward(action)) {
    return;
  }
  unawaited(() async {
    var handled = false;
    if (action.type == PushActionType.rejectCall) {
      handled = await BackgroundCallReject.reject(action);
    }
    if (!handled) {
      await FirebasePushService.storePendingAction(action);
    }
  }());
}

class PushRegistration {
  final String deviceId;
  final String platform;
  final String pushToken;
  final PushProvider pushProvider;
  final String appVersion;
  final DateTime lastSeenAt;

  const PushRegistration({
    required this.deviceId,
    required this.platform,
    required this.pushToken,
    required this.pushProvider,
    required this.appVersion,
    required this.lastSeenAt,
  });

  Map<String, dynamic> toJson() => {
        'deviceId': deviceId,
        'platform': platform,
        'pushToken': pushToken,
        'pushProvider': pushProvider.name,
        'appVersion': appVersion,
        'lastSeenAt': lastSeenAt.toUtc().toIso8601String(),
      };
}

abstract class PushService {
  Future<void> init();

  Future<PushRegistration?> currentRegistration();

  Future<PushRegistration?> updateToken(String token);

  Future<PushRegistration?> removeToken();
}

class FirebasePushService implements PushService {
  FirebasePushService._();
  static final FirebasePushService instance = FirebasePushService._();
  static const _pendingPushActionsKey = 'hestia_pending_push_actions';
  static const _notificationChannelId = 'hestia_push_sync';
  static const _callChannelId = 'hestia_incoming_calls_v2';
  static const _callSound = RawResourceAndroidNotificationSound('ringtone');
  static final _callVibrationPattern = Int64List.fromList(
    <int>[0, 900, 450, 900, 450, 900],
  );
  static final _insistentFlag = Int32List.fromList(<int>[4]);
  static const actionAcceptCall = 'accept_call';
  static const actionRejectCall = 'reject_call';
  static const actionEndCall = 'end_call';
  static const _ongoingChannelId = 'hestia_ongoing_call';
  static const _ongoingNotificationId = 2147000001;
  static final FlutterLocalNotificationsPlugin _notifications =
      FlutterLocalNotificationsPlugin();

  String? _token;
  late final TokenRetry _tokenRetry = TokenRetry(
    fetch: () => FirebaseMessaging.instance.getToken(),
    onToken: (token) {
      _token = token;
      AuthDiagnostics.event('fcm token received');
      onTokenRefresh?.call(token);
    },
    // Logged in release builds too: without a token there is no push.
    onFailure: (attempt, reason) => AuthDiagnostics.event(
      'fcm token unavailable attempt=$attempt reason=$reason',
    ),
  );
  String _appVersion = '';
  bool _initialized = false;
  StreamSubscription<String>? _tokenRefreshSub;
  bool _notificationsInitialized = false;

  /// How the app was started, for the startup diagnostics: set by init().
  String launchDescription = 'unknown';

  void Function(String token)? onTokenRefresh;
  void Function(PushAction action)? onPushAction;

  @override
  Future<void> init() async {
    final package = await PackageInfo.fromPlatform();
    _appVersion = appVersionLabel(package.version, package.buildNumber);

    if (!_isAndroid) {
      _log('FCM disabled on this platform.');
      return;
    }
    // Notification buttons that run in another isolate reach the app here.
    CallActionBridge.register(_onForwardedAction);

    try {
      FirebaseMessaging.onBackgroundMessage(
        hestiaFirebaseMessagingBackgroundHandler,
      );
      await Firebase.initializeApp();
      _initialized = true;
      _log('Firebase initialized for Android push.');
      await _initLocalNotifications();
      final launchDetails =
          await _notifications.getNotificationAppLaunchDetails();
      final launchResponse = launchDetails?.notificationResponse;
      launchDescription = launchDetails?.didNotificationLaunchApp == true
          ? 'notification (actionId=${launchResponse?.actionId ?? 'none'})'
          : 'launcher/other';
      final launchAction = launchResponse == null
          ? null
          : actionFromNotificationResponse(launchResponse);
      if (launchAction != null) {
        await _storePendingAction(launchAction);
      }

      await _tokenRetry.retryNow();

      await _tokenRefreshSub?.cancel();
      _tokenRefreshSub =
          FirebaseMessaging.instance.onTokenRefresh.listen((token) {
        final trimmed = token.trim();
        if (trimmed.isEmpty) {
          return;
        }
        _tokenRetry.stop();
        _token = trimmed;
        _log('FCM token refreshed.');
        onTokenRefresh?.call(trimmed);
      }, onError: (error) {
        _log('FCM token refresh failed: $error');
      });

      FirebaseMessaging.onMessageOpenedApp.listen((message) {
        _handleRemoteMessageAction(message);
      });

      final initialMessage =
          await FirebaseMessaging.instance.getInitialMessage();
      if (initialMessage != null) {
        unawaited(storePendingRemoteMessage(initialMessage));
      }
    } catch (error) {
      _initialized = false;
      _token = null;
      _log('Firebase push unavailable: $error');
    }
  }

  /// Asks again right away if there is still no token. Called when the server
  /// connection is back and when the app returns to the screen.
  Future<void> ensureToken() async {
    if (!_initialized || !_isAndroid || (_token?.isNotEmpty ?? false)) {
      return;
    }
    await _tokenRetry.retryNow();
  }

  @override
  Future<PushRegistration?> currentRegistration() async {
    if (!_initialized || !_isAndroid) {
      return null;
    }
    final token = _token;
    if (token == null || token.isEmpty) {
      return null;
    }
    return _registrationFor(token);
  }

  @override
  Future<PushRegistration?> updateToken(String token) async {
    if (!_isAndroid) {
      return null;
    }
    final trimmed = token.trim();
    if (trimmed.isEmpty) {
      return removeToken();
    }
    _token = trimmed;
    return _registrationFor(trimmed);
  }

  @override
  Future<PushRegistration?> removeToken() async {
    if (!_isAndroid) {
      return null;
    }
    final previous = _token;
    _token = null;
    if (previous == null || previous.isEmpty) {
      return null;
    }
    return _registrationFor(previous);
  }

  Future<PushRegistration> _registrationFor(String token) async {
    return PushRegistration(
      deviceId: await StorageService.instance.loadOrCreateDeviceId(),
      platform: StorageService.instance.platformName,
      pushToken: token,
      pushProvider: PushProvider.fcm,
      appVersion: _appVersion,
      lastSeenAt: DateTime.now().toUtc(),
    );
  }

  bool get _isAndroid =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

  Future<List<PushAction>> drainPendingActions() async {
    final prefs = await SharedPreferences.getInstance();
    final rawItems = prefs.getStringList(_pendingPushActionsKey) ?? const [];
    await prefs.remove(_pendingPushActionsKey);
    return rawItems
        .map((item) {
          try {
            return PushAction.fromJson(
                jsonDecode(item) as Map<String, dynamic>);
          } catch (_) {
            return null;
          }
        })
        .whereType<PushAction>()
        .toList();
  }

  void _onForwardedAction(PushAction action) {
    final handler = onPushAction;
    if (handler != null) {
      handler(action);
    } else {
      // The app is still starting: it drains these once it is ready.
      unawaited(storePendingAction(action));
    }
  }

  Future<void> _initLocalNotifications() async {
    if (_notificationsInitialized) {
      return;
    }
    const android = AndroidInitializationSettings('@mipmap/launcher_icon');
    await _notifications.initialize(
      settings: const InitializationSettings(android: android),
      onDidReceiveNotificationResponse: (response) {
        final action = actionFromNotificationResponse(response);
        AuthDiagnostics.event(
          'notification response (main isolate): actionId=${response.actionId} '
          'type=${action?.type.name} handler=${onPushAction != null}',
        );
        if (action != null) {
          onPushAction?.call(action);
        }
      },
      onDidReceiveBackgroundNotificationResponse:
          hestiaNotificationBackgroundHandler,
    );
    final l10n = _notificationLocalizations();
    final channel = AndroidNotificationChannel(
      _notificationChannelId,
      l10n.pushSyncChannelName,
      description: l10n.pushSyncChannelDescription,
      importance: Importance.high,
    );
    await _notifications
        .resolvePlatformSpecificImplementation<
            AndroidFlutterLocalNotificationsPlugin>()
        ?.createNotificationChannel(channel);
    final callChannel = AndroidNotificationChannel(
      _callChannelId,
      l10n.pushCallChannelName,
      description: l10n.pushCallChannelDescription,
      importance: Importance.max,
      playSound: true,
      sound: _callSound,
      enableVibration: true,
      vibrationPattern: _callVibrationPattern,
      audioAttributesUsage: AudioAttributesUsage.notificationRingtone,
    );
    await _notifications
        .resolvePlatformSpecificImplementation<
            AndroidFlutterLocalNotificationsPlugin>()
        ?.createNotificationChannel(callChannel);
    final androidNotifications =
        _notifications.resolvePlatformSpecificImplementation<
            AndroidFlutterLocalNotificationsPlugin>();
    await androidNotifications?.requestNotificationsPermission();
    await androidNotifications?.requestFullScreenIntentPermission();
    _notificationsInitialized = true;
  }

  void _handleRemoteMessageAction(RemoteMessage message) {
    final action = _actionFromRemoteMessage(message);
    if (action != null) {
      onPushAction?.call(action);
    }
  }

  static Future<void> storePendingRemoteMessage(RemoteMessage message) async {
    final action = _actionFromRemoteMessage(message);
    if (action == null ||
        action.type == PushActionType.incomingCall ||
        action.type == PushActionType.callCancelled) {
      return;
    }
    await _storePendingAction(action);
  }

  /// Fills in the name of a call push from the local contacts.
  @visibleForTesting
  static Future<PushAction?> withCallerName(PushAction? action) async {
    final callerId = action?.fromUserId;
    if (action == null ||
        callerId == null ||
        (action.type != PushActionType.incomingCall &&
            action.type != PushActionType.callCancelled)) {
      return action;
    }
    return PushAction(
      type: action.type,
      requestId: action.requestId,
      fromUserId: callerId,
      fromUsername: await PeerNames.nameFor(callerId),
      video: action.video,
    );
  }

  static Future<void> storePendingAction(PushAction action) async {
    final prefs = await SharedPreferences.getInstance();
    final rawItems = prefs.getStringList(_pendingPushActionsKey) ?? <String>[];
    final encoded = jsonEncode(action.toJson());
    if (!rawItems.contains(encoded)) {
      rawItems.add(encoded);
    }
    while (rawItems.length > 50) {
      rawItems.removeAt(0);
    }
    await prefs.setStringList(_pendingPushActionsKey, rawItems);
  }

  static Future<void> _storePendingAction(PushAction action) =>
      storePendingAction(action);

  static Future<void> showNotificationForRemoteMessage(
    RemoteMessage message,
  ) async {
    // This runs in a background isolate that never went through app startup:
    // load the saved language, otherwise the texts would fall back to English.
    await LocaleService.instance.init();
    if (message.data['type'] == 'call_answered_elsewhere') {
      // Another device of this account took the call: just stop ringing here.
      final callId = _clean(message.data['callId']);
      if (callId != null) {
        await cancelIncomingCallNotification(callId);
      }
      return;
    }
    // Someone signed in to this account on another device.
    final newLogin = message.data['type'] == 'new_login';
    final action = await withCallerName(_actionFromRemoteMessage(message));
    if (action == null && !newLogin) {
      return;
    }
    const android = AndroidInitializationSettings('@mipmap/launcher_icon');
    await _notifications.initialize(
      settings: const InitializationSettings(android: android),
      onDidReceiveBackgroundNotificationResponse:
          hestiaNotificationBackgroundHandler,
    );
    final l10n = _notificationLocalizations();
    final channel = AndroidNotificationChannel(
      _notificationChannelId,
      l10n.pushSyncChannelName,
      description: l10n.pushSyncChannelDescription,
      importance: Importance.high,
    );
    await _notifications
        .resolvePlatformSpecificImplementation<
            AndroidFlutterLocalNotificationsPlugin>()
        ?.createNotificationChannel(channel);
    final callChannel = AndroidNotificationChannel(
      _callChannelId,
      l10n.pushCallChannelName,
      description: l10n.pushCallChannelDescription,
      importance: Importance.max,
      playSound: true,
      sound: _callSound,
      enableVibration: true,
      vibrationPattern: _callVibrationPattern,
      audioAttributesUsage: AudioAttributesUsage.notificationRingtone,
    );
    await _notifications
        .resolvePlatformSpecificImplementation<
            AndroidFlutterLocalNotificationsPlugin>()
        ?.createNotificationChannel(callChannel);
    if (action == null) {
      await _notifications.show(
        id: 'new_login'.hashCode & 0x7fffffff,
        title: 'Hestia',
        body: l10n.signedInElsewhere,
        notificationDetails: NotificationDetails(
          android: AndroidNotificationDetails(
            _notificationChannelId,
            l10n.pushSyncChannelName,
            channelDescription: l10n.pushSyncChannelDescription,
            importance: Importance.high,
            priority: Priority.high,
            icon: '@mipmap/launcher_icon',
            styleInformation: BigTextStyleInformation(l10n.signedInElsewhere),
          ),
        ),
      );
      return;
    }
    if (action.type == PushActionType.incomingCall) {
      await _showIncomingCallNotification(action);
      return;
    }
    if (action.type == PushActionType.callCancelled) {
      await _showMissedCallNotification(action);
      return;
    }
    final details = NotificationDetails(
      android: AndroidNotificationDetails(
        _notificationChannelId,
        l10n.pushSyncChannelName,
        channelDescription: l10n.pushSyncChannelDescription,
        importance: Importance.high,
        priority: Priority.high,
        icon: '@mipmap/launcher_icon',
      ),
    );
    final title = action.type == PushActionType.contactRequest
        ? l10n.newContactRequestNotification
        : l10n.newMessageNotification;
    await _notifications.show(
      id: _notificationIdFor(action),
      title: 'Hestia',
      body: title,
      notificationDetails: details,
      payload: jsonEncode(action.toJson()),
    );
  }

  /// Stops the ringing notification of a call the caller has abandoned and
  /// leaves a quiet "missed call" notification that opens the chat.
  static Future<void> _showMissedCallNotification(PushAction action) async {
    // Same id as the incoming-call notification: both are keyed by callId.
    await _notifications.cancel(id: _notificationIdFor(action));
    final callerId = action.fromUserId;
    if (callerId == null || callerId.isEmpty) {
      return;
    }
    final l10n = _notificationLocalizations();
    final openChat = PushAction(
      type: PushActionType.message,
      fromUserId: callerId,
    );
    final details = NotificationDetails(
      android: AndroidNotificationDetails(
        _notificationChannelId,
        l10n.pushSyncChannelName,
        channelDescription: l10n.pushSyncChannelDescription,
        importance: Importance.high,
        priority: Priority.high,
        category: AndroidNotificationCategory.missedCall,
        icon: '@mipmap/launcher_icon',
      ),
    );
    final caller = action.fromUsername;
    await _notifications.show(
      // A different id from the ringing notification, so this one stays.
      id: ('missed:${action.requestId ?? callerId}').hashCode & 0x7fffffff,
      title: caller == null || caller.isEmpty ? 'Hestia' : caller,
      body: l10n.missedCallNotification,
      notificationDetails: details,
      payload: jsonEncode(openChat.toJson()),
    );
  }

  /// Removes the ringing notification of [callId], e.g. once the call screen
  /// is open and the call is being answered.
  static Future<void> cancelIncomingCallNotification(String callId) {
    AuthDiagnostics.event(
      'call notification cancel caller=${AuthDiagnostics.caller(frames: 2)}',
    );
    return _notifications.cancel(
      id: _notificationIdFor(
        PushAction(type: PushActionType.incomingCall, requestId: callId),
      ),
    );
  }

  /// Called when the app is running and learns that a ringing call was
  /// cancelled (push or socket).
  static Future<void> dismissIncomingCall(PushAction action) =>
      _showMissedCallNotification(action);

  /// "Call in progress · name": an ongoing, silent notification that is also
  /// the notification of a foreground service of type microphone (camera for
  /// video), so the microphone keeps working with the screen off or the app in
  /// the background. Has an "End call" button; tapping it opens the app.
  static Future<void> startOngoingCall({
    required String peerName,
    required bool video,
  }) async {
    try {
      final l10n = _notificationLocalizations();
      final android = _notifications.resolvePlatformSpecificImplementation<
          AndroidFlutterLocalNotificationsPlugin>();
      await android?.createNotificationChannel(
        AndroidNotificationChannel(
          _ongoingChannelId,
          l10n.callInProgress,
          importance: Importance.low,
          playSound: false,
          enableVibration: false,
        ),
      );
      await android?.startForegroundService(
        id: _ongoingNotificationId,
        title: 'Hestia',
        body: '${l10n.callInProgress} · $peerName',
        payload: jsonEncode({'type': 'ongoing_call'}),
        notificationDetails: AndroidNotificationDetails(
          _ongoingChannelId,
          l10n.callInProgress,
          importance: Importance.low,
          priority: Priority.low,
          category: AndroidNotificationCategory.call,
          visibility: NotificationVisibility.public,
          ongoing: true,
          autoCancel: false,
          playSound: false,
          enableVibration: false,
          onlyAlertOnce: true,
          icon: '@mipmap/launcher_icon',
          actions: [
            AndroidNotificationAction(
              actionEndCall,
              l10n.endCall,
              cancelNotification: false,
              semanticAction: SemanticAction.none,
            ),
          ],
        ),
        foregroundServiceTypes: {
          AndroidServiceForegroundType.foregroundServiceTypeMicrophone,
          if (video) AndroidServiceForegroundType.foregroundServiceTypeCamera,
        },
      );
      AuthDiagnostics.event(
          'ongoing call notification + foreground service on');
    } catch (error) {
      AuthDiagnostics.event(
        'ongoing call notification failed (${error.runtimeType})',
      );
    }
  }

  /// Ends the ongoing-call notification and its foreground service. Safe to
  /// call when there is none.
  static Future<void> stopOngoingCall() async {
    try {
      await _notifications
          .resolvePlatformSpecificImplementation<
              AndroidFlutterLocalNotificationsPlugin>()
          ?.stopForegroundService();
      await _notifications.cancel(id: _ongoingNotificationId);
      AuthDiagnostics.event(
          'ongoing call notification + foreground service off');
    } catch (_) {}
  }

  /// The call arrived over the socket while the app is open: post the same
  /// ringing notification the push would, so the sound has one source. If the
  /// notification is already showing nothing is posted (see
  /// [_showIncomingCallNotification]).
  static Future<void> ensureIncomingCallNotification(
    PushAction action,
  ) async {
    try {
      await _showIncomingCallNotification(action);
    } catch (error) {
      AuthDiagnostics.event(
        'ensureIncomingCallNotification failed (${error.runtimeType})',
      );
    }
  }

  static Future<void> _showIncomingCallNotification(PushAction action) async {
    // A call is announced by a push AND, with the app alive, by the socket:
    // two posts of the same notification. The second one is an update, which
    // the system mutes as "recently noisy" and the ringing sound of the first
    // is stopped within milliseconds (seen on a Note 5: NotificationService
    // "Muting recently noisy", SystemUI player started and stopped 10 ms
    // apart). So whoever comes second must not post at all.
    final id = _notificationIdFor(action);
    final active = await _notifications.getActiveNotifications();
    if (active.any((notification) => notification.id == id)) {
      AuthDiagnostics.event(
        'incoming call notification already showing; not posting it again',
      );
      return;
    }
    final l10n = _notificationLocalizations();
    final body = action.video
        ? l10n.incomingVideoCallNotification
        : l10n.incomingVoiceCallNotification;
    final payload = jsonEncode(action.toJson());
    final details = NotificationDetails(
      android: AndroidNotificationDetails(
        _callChannelId,
        l10n.pushCallChannelName,
        channelDescription: l10n.pushCallChannelDescription,
        importance: Importance.max,
        priority: Priority.max,
        category: AndroidNotificationCategory.call,
        // Show the call, with its buttons, on the lock screen too.
        visibility: NotificationVisibility.public,
        fullScreenIntent: true,
        sound: _callSound,
        playSound: true,
        audioAttributesUsage: AudioAttributesUsage.notificationRingtone,
        vibrationPattern: _callVibrationPattern,
        additionalFlags: _insistentFlag,
        timeoutAfter: 45000,
        ongoing: true,
        autoCancel: false,
        icon: '@mipmap/launcher_icon',
        actions: [
          AndroidNotificationAction(
            actionRejectCall,
            l10n.rejectCall,
            cancelNotification: true,
            semanticAction: SemanticAction.none,
          ),
          AndroidNotificationAction(
            actionAcceptCall,
            l10n.accept,
            showsUserInterface: true,
            cancelNotification: true,
            semanticAction: SemanticAction.call,
          ),
        ],
      ),
    );
    await _notifications.show(
      id: _notificationIdFor(action),
      title: 'Hestia',
      body: body,
      notificationDetails: details,
      payload: payload,
    );
  }

  static PushAction? actionFromNotificationResponse(
    NotificationResponse response,
  ) {
    final action = _actionFromPayload(response.payload);
    if (action == null) {
      return null;
    }
    if (response.actionId == actionEndCall) {
      return const PushAction(type: PushActionType.endCall);
    }
    if (action.type == PushActionType.incomingCall &&
        (response.actionId == actionRejectCall ||
            response.actionId == actionAcceptCall)) {
      // Only the buttons decide. A plain tap, or the full-screen intent that
      // the system fires on its own when the phone is locked, must never
      // answer the call.
      return PushAction(
        type: response.actionId == actionRejectCall
            ? PushActionType.rejectCall
            : PushActionType.acceptCall,
        requestId: action.requestId,
        fromUserId: action.fromUserId,
        fromUsername: action.fromUsername,
        video: action.video,
      );
    }
    return action;
  }

  static AppLocalizations _notificationLocalizations() {
    final languageCode = LocaleService.resolveLanguageCode(
      saved: LocaleService.instance.languageCode,
      system: PlatformDispatcher.instance.locale.languageCode,
    );
    return lookupAppLocalizations(Locale(languageCode));
  }

  static PushAction? _actionFromRemoteMessage(RemoteMessage message) {
    final data = message.data;
    final type = data['type'] ?? '';
    if (type == 'message') {
      return PushAction(
        type: PushActionType.message,
        messageId: _clean(data['messageId']),
        fromUserId: _clean(data['fromUserId']),
      );
    }
    if (type == 'contact_request') {
      return PushAction(
        type: PushActionType.contactRequest,
        requestId: _clean(data['requestId']),
        fromUserId: _clean(data['fromUserId']),
      );
    }
    if (type == 'call_cancelled') {
      return PushAction(
        type: PushActionType.callCancelled,
        requestId: _clean(data['callId']),
        fromUserId: _clean(data['fromUserId']),
        fromUsername: _clean(data['fromUsername']),
      );
    }
    if (type == 'incoming_call') {
      return PushAction(
        type: PushActionType.incomingCall,
        requestId: _clean(data['callId']),
        fromUserId: _clean(data['fromUserId']),
        fromUsername: _clean(data['fromUsername']),
        video: data['callType'] == 'video' || data['video'] == 'true',
      );
    }
    return null;
  }

  static PushAction? _actionFromPayload(String? payload) {
    if (payload == null || payload.isEmpty) {
      return null;
    }
    try {
      return PushAction.fromJson(jsonDecode(payload) as Map<String, dynamic>);
    } catch (_) {
      return null;
    }
  }

  static int _notificationIdFor(PushAction action) {
    final raw = action.messageId ?? action.requestId ?? action.fromUserId ?? '';
    return raw.hashCode & 0x7fffffff;
  }

  static String? _clean(Object? value) {
    final text = value?.toString().trim();
    return text == null || text.isEmpty ? null : text;
  }

  void _log(String message) {
    if (kDebugMode) {
      debugPrint('[PushService] $message');
    }
  }
}
