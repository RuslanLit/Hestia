import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hestia/services/push_service.dart';

NotificationResponse _response({String? actionId}) => NotificationResponse(
      notificationResponseType: actionId == null
          ? NotificationResponseType.selectedNotification
          : NotificationResponseType.selectedNotificationAction,
      actionId: actionId,
      payload: _callPayload,
    );

final _callPayload =
    '{"type":"incoming_call","requestId":"call-1","fromUserId":"u2",'
    '"fromUsername":"Оля","callType":"video"}';

void main() {
  PushAction? parse({String? actionId}) =>
      FirebasePushService.actionFromNotificationResponse(
        _response(actionId: actionId),
      );

  test('a plain tap on a call notification only opens it', () {
    final action = parse();
    expect(action!.type, PushActionType.incomingCall);
    expect(action.requestId, 'call-1');
  });

  test('the full-screen intent (no action id) never answers the call', () {
    final action = FirebasePushService.actionFromNotificationResponse(
      NotificationResponse(
        notificationResponseType: NotificationResponseType.selectedNotification,
        payload: _callPayload,
      ),
    );
    expect(action!.type, PushActionType.incomingCall);
  });

  test('only the Accept button accepts', () {
    final action = parse(actionId: FirebasePushService.actionAcceptCall);
    expect(action!.type, PushActionType.acceptCall);
    expect(action.requestId, 'call-1');
    expect(action.fromUserId, 'u2');
    expect(action.video, isTrue);
  });

  test('the Decline button rejects', () {
    final action = parse(actionId: FirebasePushService.actionRejectCall);
    expect(action!.type, PushActionType.rejectCall);
    expect(action.requestId, 'call-1');
  });

  test('accept survives being stored as a pending action', () {
    final restored = PushAction.fromJson(
      const PushAction(
        type: PushActionType.acceptCall,
        requestId: 'call-1',
        fromUserId: 'u2',
        video: true,
      ).toJson(),
    );
    expect(restored.type, PushActionType.acceptCall);
    expect(restored.video, isTrue);
  });

  test('other notifications are unaffected by action ids', () {
    final action = FirebasePushService.actionFromNotificationResponse(
      NotificationResponse(
        notificationResponseType: NotificationResponseType.selectedNotification,
        payload: '{"type":"message","messageId":"m1","fromUserId":"u2"}',
      ),
    );
    expect(action!.type, PushActionType.message);
  });
}
