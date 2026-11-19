import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

import '../config.dart';
import 'auth_diagnostics.dart';
import 'push_service.dart';

/// Rejects a call from the notification when no app is running: opens a
/// short-lived socket, logs in with the saved session, sends call_rejected,
/// closes. Only used when there is no running app (see CallActionBridge), so
/// it never competes with the app's own socket.
class BackgroundCallReject {
  BackgroundCallReject._();

  static const _storage = FlutterSecureStorage(
    aOptions: AndroidOptions(resetOnError: false),
  );

  /// True when the server was sent the rejection.
  static Future<bool> reject(PushAction action) async {
    final callId = action.requestId;
    final peerId = action.fromUserId;
    if (callId == null || callId.isEmpty || peerId == null || peerId.isEmpty) {
      AuthDiagnostics.event('background reject: no callId/peer in the action');
      return false;
    }
    WebSocketChannel? channel;
    try {
      final prefs = await SharedPreferences.getInstance();
      final userId = prefs.getString('userId');
      final nickname = prefs.getString('nickname');
      final token = await AuthDiagnostics.readSecureRetrying(
        _storage,
        'authToken',
        owner: 'BackgroundCallReject',
      );
      if (userId == null || nickname == null || token == null || token.isEmpty) {
        AuthDiagnostics.event('background reject: no saved session');
        return false;
      }
      await AppConfig.init();
      channel = WebSocketChannel.connect(Uri.parse(AppConfig.wsUrl));
      await channel.ready.timeout(const Duration(seconds: 6));

      final done = Completer<bool>();
      final subscription = channel.stream.listen((raw) {
        try {
          final json = jsonDecode(raw as String);
          final type = json is Map ? json['type'] : null;
          if (type == 'auth_ok' && !done.isCompleted) {
            channel!.sink.add(jsonEncode({
              'type': 'call_rejected',
              'callId': callId,
              'toUserId': peerId,
            }));
            // Give the server a moment to read it before the socket closes.
            Timer(const Duration(milliseconds: 500), () {
              if (!done.isCompleted) {
                done.complete(true);
              }
            });
          } else if (type == 'error' && !done.isCompleted) {
            done.complete(false);
          }
        } catch (_) {}
      }, onError: (_) {
        if (!done.isCompleted) {
          done.complete(false);
        }
      });
      channel.sink.add(jsonEncode({
        'type': 'auth',
        'userId': userId,
        'nickname': nickname,
        'authToken': token,
        'deviceId': prefs.getString('deviceId') ?? '',
        'deviceName': '${defaultTargetPlatform.name} device',
        'platform': defaultTargetPlatform.name,
      }));
      final ok = await done.future.timeout(
        const Duration(seconds: 8),
        onTimeout: () => false,
      );
      await subscription.cancel();
      AuthDiagnostics.event('background reject: sent=$ok');
      return ok;
    } catch (error) {
      AuthDiagnostics.event(
        'background reject failed (${error.runtimeType})',
      );
      return false;
    } finally {
      unawaited(channel?.sink.close().catchError((_) {}) ?? Future<void>.value());
    }
  }
}
