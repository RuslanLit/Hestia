import 'dart:isolate';
import 'dart:ui';

import 'auth_diagnostics.dart';
import 'push_service.dart';

/// Notification buttons are delivered by flutter_local_notifications to a
/// SEPARATE isolate/engine when they are broadcast actions ("Reject"), even
/// when the app is running. That isolate cannot touch CallService, so the
/// running app registers a port here and the other isolate forwards the action
/// to it. When no app is running there is no port, and the caller falls back.
class CallActionBridge {
  CallActionBridge._();

  static const _portName = 'hestia_notification_actions';
  static ReceivePort? _port;

  /// Main isolate: listen for actions forwarded from the notification isolate.
  static void register(void Function(PushAction action) onAction) {
    IsolateNameServer.removePortNameMapping(_portName);
    _port?.close();
    final port = ReceivePort();
    _port = port;
    IsolateNameServer.registerPortWithName(port.sendPort, _portName);
    port.listen((message) {
      if (message is! Map) {
        return;
      }
      final action = PushAction.fromJson(Map<String, dynamic>.from(message));
      AuthDiagnostics.event(
        'action bridge: received ${action.type.name} '
        'callId=${_short(action.requestId)}',
      );
      onAction(action);
    });
  }

  /// Any isolate: hand [action] to the running app. False when none is
  /// running.
  static bool forward(PushAction action) {
    final port = IsolateNameServer.lookupPortByName(_portName);
    if (port == null) {
      return false;
    }
    port.send(action.toJson());
    return true;
  }

  static String _short(String? value) =>
      value == null || value.length < 8 ? '$value' : value.substring(0, 8);
}
