import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';

import 'config.dart';
import 'l10n/app_localizations.dart';
import 'l10n/l10n.dart';
import 'screens/call_screen.dart';
import 'screens/chat_screen.dart';
import 'screens/chat_list_screen.dart';
import 'screens/onboarding_screen.dart';
import 'screens/splash_screen.dart';
import 'services/auth_diagnostics.dart';
import 'services/background_service.dart';
import 'services/call_service.dart';
import 'screens/login_screen.dart';
import 'services/chat_service.dart';
import 'services/diagnostic_service.dart';
import 'services/locale_service.dart';
import 'services/micro_onboarding_service.dart';
import 'services/push_service.dart';
import 'services/retention_service.dart';
import 'services/storage_service.dart';
import 'services/system_channel.dart';
import 'services/theme_service.dart';
import 'theme/app_theme.dart';
import 'widgets/motion.dart';
import 'widgets/notifications.dart';
import 'widgets/ui_kit.dart';

/// The app was started by a call notification (the "Accept" button or the
/// full-screen call). The call screen is the first thing on the screen, before
/// anything is loaded; the rest of the start-up runs behind it.
class FastCallLaunch {
  final String peerNickname;
  const FastCallLaunch(this.peerNickname);

  static FastCallLaunch? from(Map<String, dynamic>? info) {
    final payload = info?['payload'];
    if (payload is! String || payload.isEmpty) {
      return null;
    }
    try {
      final json = jsonDecode(payload);
      if (json is! Map<String, dynamic>) {
        return null;
      }
      final type = json['type'];
      if (type != 'accept_call' && type != 'incoming_call') {
        return null;
      }
      final name = json['fromUsername'];
      return FastCallLaunch(name is String ? name : '');
    } catch (_) {
      return null;
    }
  }
}

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  // Our own channel, answered by MainActivity: no plugin start-up involved.
  final info = await SystemChannel.launchInfo();
  runApp(HestiaApp(fastCall: FastCallLaunch.from(info)));
}

class HestiaApp extends StatefulWidget {
  const HestiaApp({super.key, this.fastCall});

  final FastCallLaunch? fastCall;

  @override
  State<HestiaApp> createState() => _HestiaAppState();
}

class _HestiaAppState extends State<HestiaApp> with WidgetsBindingObserver {
  final _chat = ChatService.instance;
  final _locale = LocaleService.instance;
  final _theme = ThemeService.instance;
  final _background = BackgroundService.instance;
  final _navigatorKey = GlobalKey<NavigatorState>();
  int _homeTabIndex = 0;
  int _homeRevision = 0;
  bool _ready = false;
  bool _listenersAttached = false;
  bool _showOnboarding = false;
  bool _initialRegisterMode = false;
  String? _error;
  Timer? _errorTimer;
  FastCallLaunch? _fastCall;
  Timer? _fastCallTimeout;

  @override
  void initState() {
    super.initState();
    _fastCall = widget.fastCall;
    if (_fastCall != null) {
      AuthDiagnostics.event('fast call screen shown before bootstrap');
      // Safety net: if nothing came of the call, show the normal app.
      _fastCallTimeout = Timer(const Duration(seconds: 40), _endFastCall);
    }
    WidgetsBinding.instance.addObserver(this);
    unawaited(_bootstrap());
  }

  Future<void> _bootstrap() async {
    final total = Stopwatch()..start();
    Future<void> step(String name, Future<void> Function() run) async {
      final watch = Stopwatch()..start();
      await run();
      AuthDiagnostics.event(
        'bootstrap step=$name ms=${watch.elapsedMilliseconds} '
        'total=${total.elapsedMilliseconds}',
      );
    }

    // AppConfig and Storage first (the first SharedPreferences call is slow
    // on a cold start and both wait for it), together; the rest does not
    // depend on them or on each other.
    await Future.wait([
      step('AppConfig', AppConfig.init),
      step('Storage', StorageService.instance.init),
    ]);
    await Future.wait([
      step('Locale', LocaleService.instance.init),
      step('Theme', ThemeService.instance.init),
      step('Background', BackgroundService.instance.init),
      step('MicroOnboarding', MicroOnboardingService.instance.init),
      step('Retention', RetentionService.instance.init),
      step('Diagnostic', DiagnosticService.instance.init),
      step('Firebase', FirebasePushService.instance.init),
    ]);
    unawaited(_logStartup());
    // The app can be started in the background (by a push): tell the server
    // the right state from the first login on.
    final startState = WidgetsBinding.instance.lifecycleState;
    if (startState != null && startState != AppLifecycleState.resumed) {
      _chat.setClientAppState('background');
    }
    await step('ChatService.init', ChatService.instance.init);
    if (!mounted) {
      return;
    }
    _chat.addListener(_refresh);
    _locale.addListener(_refresh);
    _theme.addListener(_refresh);
    _background.addListener(_refresh);
    _listenersAttached = true;
    _showOnboarding = StorageService.instance.loadProfile() == null &&
        !StorageService.instance.hasSeenOnboarding;
    FirebasePushService.instance.onPushAction = _handlePushAction;
    unawaited(_drainPendingPushActions());
    _chat.onError = (message) {
      if (!mounted) {
        return;
      }
      _showTransientError(message);
    };
    setState(() {
      _ready = true;
    });
    if (_chat.profile == null) {
      _endFastCall();
    }
    AuthDiagnostics.event(
      'bootstrap ready total=${total.elapsedMilliseconds}',
    );
    CallService.instance.onIncomingCall = (info) {
      AuthDiagnostics.event('incoming call: showing the call screen');
      unawaited(FirebasePushService.ensureIncomingCallNotification(
        PushAction(
          type: PushActionType.incomingCall,
          requestId: info.callId,
          fromUserId: info.fromUserId,
          fromUsername: info.fromNickname,
          video: info.video,
        ),
      ));
      _showCallScreen(info.fromNickname);
    };
    CallService.instance.onAutoAcceptCall = _openCallAndAccept;
    CallService.instance.onMediaReady = () {
      final call = CallService.instance;
      final peerId = call.currentPeerId;
      final name = call.incomingCall?.fromNickname ??
          (peerId == null ? '' : _chat.peerNameFor(peerId));
      unawaited(FirebasePushService.startOngoingCall(
        peerName: name,
        video: call.isVideoEnabled,
      ));
    };
    CallService.instance.onCallFinished = () {
      unawaited(FirebasePushService.stopOngoingCall());
    };
    CallService.instance.onNoAnswer = () {
      final context = _navigatorKey.currentContext;
      if (!mounted || context == null) {
        return;
      }
      _showTransientError(context.l10n.callNoAnswer);
    };
    CallService.instance.onError = (message) {
      if (!mounted) {
        return;
      }
      _showTransientError(message);
    };
  }

  void _endFastCall() {
    _fastCallTimeout?.cancel();
    if (_fastCall == null) {
      return;
    }
    AuthDiagnostics.event('fast call screen closed');
    if (mounted) {
      setState(() {
        _fastCall = null;
      });
    } else {
      _fastCall = null;
    }
  }

  void _showTransientError(String message) {
    _errorTimer?.cancel();
    setState(() {
      _error = message;
    });
    _errorTimer = Timer(const Duration(seconds: 4), () {
      if (!mounted || _error != message) {
        return;
      }
      setState(() {
        _error = null;
      });
    });
  }

  Future<void> _finishOnboarding({required bool registerMode}) async {
    await StorageService.instance.markOnboardingSeen();
    if (!mounted) {
      return;
    }
    setState(() {
      _showOnboarding = false;
      _initialRegisterMode = registerMode;
    });
  }

  @override
  void dispose() {
    if (_listenersAttached) {
      _chat.removeListener(_refresh);
      _locale.removeListener(_refresh);
      _theme.removeListener(_refresh);
      _background.removeListener(_refresh);
    }
    WidgetsBinding.instance.removeObserver(this);
    _errorTimer?.cancel();
    _fastCallTimeout?.cancel();
    _chat.onError = null;
    FirebasePushService.instance.onPushAction = null;
    CallService.instance.onIncomingCall = null;
    CallService.instance.onAutoAcceptCall = null;
    CallService.instance.onMediaReady = null;
    CallService.instance.onCallFinished = null;
    CallService.instance.onNoAnswer = null;
    CallService.instance.cancelAutoAccept();
    CallService.instance.onError = null;
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // The server decides about push from this: a socket of a locked or
    // backgrounded phone is open, but nobody sees what arrives on it.
    _chat.setClientAppState(
      state == AppLifecycleState.resumed ? 'foreground' : 'background',
    );
    if (state == AppLifecycleState.resumed) {
      unawaited(_drainPendingPushActions());
      // The connection may have dropped while the app was in the background.
      // setAppInBackground(false) reconnects right away if it is needed.
      _chat.setAppInBackground(false);
      if (_ready) {
        unawaited(_chat.ensureConnected());
      }
    } else if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.hidden ||
        state == AppLifecycleState.detached) {
      _chat.setAppInBackground(true);
    }
  }

  void _refresh() {
    if (mounted) {
      setState(() {});
    }
  }

  Future<void> _login(String nickname, String password) async {
    setState(() {
      _error = null;
    });
    await _chat.login(nickname, password);
    if (mounted) {
      setState(() {});
    }
  }

  Future<void> _register(
    String nickname,
    String password,
    String inviteCode,
  ) async {
    setState(() {
      _error = null;
    });
    await _chat.register(nickname, password, inviteCode: inviteCode);
    if (mounted) {
      setState(() {});
    }
  }

  /// One line per start: how the app was started and whether the phone is
  /// locked, next to what secure storage returned (logged where it is read).
  Future<void> _logStartup() async {
    final info = await SystemChannel.launchInfo();
    final nativeEvents = info?['nativeEvents'];
    if (nativeEvents is List) {
      for (final line in nativeEvents) {
        AuthDiagnostics.event('$line');
      }
    }
    AuthDiagnostics.event(
      'start: launch=${FirebasePushService.instance.launchDescription} '
      'intentAction=${info?['action']} keyguardLocked=${info?['keyguardLocked']} '
      'interactive=${info?['interactive']} fromHistory=${info?['fromHistory']} '
      'lifecycle=${WidgetsBinding.instance.lifecycleState?.name}',
    );
  }

  Future<void> _drainPendingPushActions() async {
    final actions = await FirebasePushService.instance.drainPendingActions();
    for (final action in actions) {
      await _handlePushAction(action);
    }
  }

  bool _callScreenOpen = false;

  /// The one call screen: it is the app's home when the app was started by the
  /// call (see FastCallLaunch), otherwise a route pushed on top. Asking for it
  /// while it is already there does nothing, so every way a call can arrive
  /// (full-screen intent, socket, notification tap) ends up on the same screen,
  /// and answering switches this same screen to the conversation.
  void _showCallScreen(String peerNickname) {
    if (_fastCall != null || _callScreenOpen) {
      return;
    }
    final navigator = _navigatorKey.currentState;
    if (navigator == null) {
      return;
    }
    _callScreenOpen = true;
    unawaited(
      navigator
          .push(HestiaMotion.route(
            (_) => CallScreen(peerNickname: peerNickname),
          ))
          .whenComplete(() => _callScreenOpen = false),
    );
  }

  /// The call was accepted from its notification: show the call screen and
  /// accept through the single entry point (a repeat for the same call does
  /// nothing).
  void _openCallAndAccept(IncomingCallInfo info) {
    AuthDiagnostics.event('accept: call screen + acceptIncoming');
    _showCallScreen(info.fromNickname);
    unawaited(CallService.instance.acceptIncoming(info.callId));
  }

  void _showCallAlreadyEnded() {
    _endFastCall();
    final context = _navigatorKey.currentContext;
    if (!mounted || context == null) {
      return;
    }
    _showTransientError(context.l10n.callAlreadyEnded);
  }

  Future<void> _acceptCallFromNotification(PushAction action) async {
    final callId = action.requestId;
    if (callId == null || callId.isEmpty) {
      return;
    }
    final call = CallService.instance;
    if (call.state == CallState.incoming &&
        call.incomingCall?.callId == callId) {
      // The offer is already here (and maybe ringing in the app): accept it.
      _openCallAndAccept(call.incomingCall!);
      return;
    }
    if (call.state != CallState.idle) {
      // Already in this call, or busy with another one.
      return;
    }
    // The offer is on its way (get_call_offer). Accept it as soon as it
    // arrives, without ringing again.
    call.expectAutoAccept(callId, onFailed: _showCallAlreadyEnded);
    await _chat.syncAfterPush(action);
  }

  /// The call notification was opened (tapped, or its full-screen intent
  /// fired on a locked phone). Show the ringing screen and let the user pick:
  /// nothing here answers the call.
  Future<void> _openIncomingCallFromNotification(PushAction action) async {
    final callId = action.requestId;
    if (callId == null || callId.isEmpty) {
      return;
    }
    // The notification is the one source of the ringing sound and stays until
    // the call is answered, rejected, cancelled, times out or is taken by
    // another device (CallService.reset / CallScreen cancel it). If the call
    // is already gone there is no dialog, so cancel it here.
    final call = CallService.instance;
    if (call.state != CallState.idle) {
      // Already ringing in the app (or busy): the dialog is on its way.
      return;
    }
    call.expectCallOffer(
      callId,
      onFailed: () {
        unawaited(FirebasePushService.cancelIncomingCallNotification(callId));
        _showCallAlreadyEnded();
      },
    );
    await _chat.syncAfterPush(action);
  }

  Future<void> _handlePushAction(PushAction action) async {
    AuthDiagnostics.event(
      'push action: ${action.type.name} callId=${action.requestId}',
    );
    if (action.type == PushActionType.incomingCall ||
        action.type == PushActionType.acceptCall) {
      if (_chat.profile == null &&
          StorageService.instance.loadProfile() == null) {
        return;
      }
      if (action.type == PushActionType.acceptCall) {
        await _acceptCallFromNotification(action);
      } else {
        await _openIncomingCallFromNotification(action);
      }
      return;
    }
    if (action.type == PushActionType.endCall) {
      AuthDiagnostics.event('end call from the ongoing notification');
      final call = CallService.instance;
      if (call.state == CallState.connected ||
          call.state == CallState.calling) {
        call.endCall();
      } else {
        unawaited(FirebasePushService.stopOngoingCall());
      }
      return;
    }
    if (action.type != PushActionType.rejectCall &&
        action.type != PushActionType.callCancelled) {
      await _chat.syncAfterPush(action);
    }
    if (!mounted || _chat.profile == null) {
      return;
    }

    if (action.type == PushActionType.contactRequest) {
      setState(() {
        _homeTabIndex = 2;
        _homeRevision++;
      });
      _navigatorKey.currentState?.popUntil((route) => route.isFirst);
      return;
    }

    if (action.type == PushActionType.rejectCall) {
      AuthDiagnostics.event('reject from notification: handling in the app');
      final call = CallService.instance;
      if (call.state == CallState.incoming &&
          call.incomingCall?.callId == action.requestId) {
        // Ringing in the app: reject through CallService, which sends
        // call_rejected, removes the notification and closes the call screen.
        call.rejectIncoming(action.requestId!);
      } else {
        await _chat.rejectPushCall(action);
        unawaited(FirebasePushService.cancelIncomingCallNotification(
          action.requestId ?? '',
        ));
      }
      return;
    }

    if (action.type == PushActionType.callCancelled) {
      // Nothing to open: the notification code already showed a missed call.
      return;
    }

    final peerUserId = action.fromUserId;
    if (peerUserId == null || peerUserId.isEmpty) {
      return;
    }
    _navigatorKey.currentState?.popUntil((route) => route.isFirst);
    final peerName = _chat.peerNameFor(peerUserId);
    await _navigatorKey.currentState?.push(
      HestiaMotion.route(
        (_) => ChatScreen(
          peerUserId: peerUserId,
          peerNickname: peerName,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final loggedIn = _ready && _chat.profile != null;

    return MaterialApp(
      navigatorKey: _navigatorKey,
      debugShowCheckedModeBanner: false,
      locale: _locale.locale,
      supportedLocales: AppLocalizations.supportedLocales,
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      localeResolutionCallback: (locale, supportedLocales) {
        if (locale == null) {
          return const Locale('en');
        }
        for (final supported in supportedLocales) {
          if (supported.languageCode == locale.languageCode) {
            return supported;
          }
        }
        return const Locale('en');
      },
      theme: AppTheme.lightTheme,
      darkTheme: AppTheme.darkTheme,
      themeMode: _theme.themeMode,
      home: Builder(
        builder: (context) => Stack(
          children: [
            AnimatedSwitcher(
              duration: HestiaMotion.slow,
              switchInCurve: HestiaMotion.curve,
              switchOutCurve: Curves.easeInOut,
              child: _fastCall != null
                  ? CallScreen(
                      key: const ValueKey('fast_call'),
                      peerNickname: _fastCall!.peerNickname,
                      pending: true,
                      onFinished: _endFastCall,
                    )
                  : !_ready
                      ? const SplashScreen(key: ValueKey('splash'))
                      : !loggedIn && _showOnboarding
                          ? OnboardingScreen(
                              key: const ValueKey('onboarding'),
                              onFinish: _finishOnboarding,
                            )
                          : loggedIn
                              ? ChatListScreen(
                                  key: ValueKey('chat_list_$_homeRevision'),
                                  initialTabIndex: _homeTabIndex,
                                )
                              : LoginScreen(
                                  key: const ValueKey('login'),
                                  onLogin: _login,
                                  onRegister: _register,
                                  onRestore: _chat.importEncryptedBackup,
                                  initialRegisterMode: _initialRegisterMode,
                                ),
            ),
            if (_error != null)
              Positioned(
                left: 0,
                right: 0,
                bottom: 0,
                child: HestiaNotificationBanner(
                  message: context.localizedError(_error!),
                  tone: HestiaStatusTone.error,
                ),
              ),
          ],
        ),
      ),
    );
  }
}
