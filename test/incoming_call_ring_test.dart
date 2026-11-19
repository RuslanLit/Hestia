import 'package:flutter_test/flutter_test.dart';
import 'package:hestia/models/models.dart';
import 'package:hestia/services/call_log.dart';
import 'package:hestia/services/call_service.dart';
import 'package:hestia/services/push_service.dart';

Map<String, dynamic> _offer(String callId, {bool video = false}) => {
      'type': 'call_offer_init',
      'callId': callId,
      'fromUserId': 'u2',
      'fromNickname': 'Руслан',
      'video': video,
    };

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('CallService ringing', () {
    final call = CallService.instance;
    final cancelled = <String>[];
    final missed = <PushAction>[];
    final logged = <CallLogEntry>[];
    final sent = <Map<String, dynamic>>[];

    setUp(() {
      cancelled.clear();
      missed.clear();
      logged.clear();
      sent.clear();
      call.ringTimeout = const Duration(seconds: 45);
      call.cancelCallNotification = (id) async => cancelled.add(id);
      call.showMissedCall = (action) async => missed.add(action);
      call.onCallLogged = logged.add;
      call.onIncomingCall = null;
      call.onAutoAcceptCall = null;
      call.sendSignal = sent.add;
    });

    tearDown(() async {
      // Leave the singleton idle for the next test.
      await call.handleSignal({'type': 'call_ended', 'callId': 'any'});
      call.rejectCall();
    });

    test('the caller hangs up: idle, notification cancelled, missed call',
        () async {
      await call.handleSignal(_offer('c1'));
      expect(call.state, CallState.incoming);

      await call.handleSignal({'type': 'call_ended', 'callId': 'c1'});

      expect(call.state, CallState.idle);
      expect(cancelled, contains('c1'));
      expect(missed.single.type, PushActionType.callCancelled);
      expect(logged.single.record.outcome, CallOutcome.missed);
    });

    test('nobody answers: after the timeout it stops, once', () async {
      call.ringTimeout = const Duration(milliseconds: 60);
      await call.handleSignal(_offer('c2'));
      expect(call.state, CallState.incoming);

      await Future<void>.delayed(const Duration(milliseconds: 200));

      expect(call.state, CallState.idle);
      expect(call.incomingCall, isNull);
      expect(cancelled, contains('c2'));
      expect(missed.single.requestId, 'c2');
      expect(logged.single.record.outcome, CallOutcome.missed);
      expect(logged.single.record.outgoing, isFalse);
    });

    test('declining silences the notification and sends the rejection',
        () async {
      await call.handleSignal(_offer('c3'));
      call.rejectCall();
      expect(call.state, CallState.idle);
      expect(cancelled, contains('c3'));
      expect(sent.single['type'], 'call_rejected');
      expect(logged.single.record.outcome, CallOutcome.declined);
      // The timeout must not fire afterwards.
      call.ringTimeout = const Duration(milliseconds: 10);
      await Future<void>.delayed(const Duration(milliseconds: 60));
      expect(missed, isEmpty);
    });

    test('answered on another device of the account: stop, no missed call',
        () async {
      await call.handleSignal(_offer('c4'));
      await call
          .handleSignal({'type': 'call_handled_elsewhere', 'callId': 'c4'});
      expect(call.state, CallState.idle);
      expect(cancelled, contains('c4'));
      expect(logged, isEmpty, reason: 'not a missed call');
      expect(missed, isEmpty);
    });

    test('handled-elsewhere for another call changes nothing', () async {
      await call.handleSignal(_offer('c5'));
      await call
          .handleSignal({'type': 'call_handled_elsewhere', 'callId': 'other'});
      expect(call.state, CallState.incoming);
    });

    test('acceptIncoming/rejectIncoming: only the ringing call, only once',
        () async {
      await call.handleSignal(_offer('c7'));
      // Another call id: nothing happens.
      call.rejectIncoming('other');
      expect(call.state, CallState.incoming);
      // The notification button and the screen button at the same time.
      call.rejectIncoming('c7');
      call.rejectIncoming('c7');
      expect(call.state, CallState.idle);
      expect(sent.where((m) => m['type'] == 'call_rejected'), hasLength(1));
      expect(cancelled, contains('c7'));
    });

    test('rejectIncoming after the call is gone does nothing', () async {
      await call.handleSignal(_offer('c8'));
      await call.handleSignal({'type': 'call_ended', 'callId': 'c8'});
      sent.clear();
      call.rejectIncoming('c8');
      expect(sent, isEmpty);
    });

    test('every listener hears state changes', () async {
      final seen = <CallState>[];
      void listener() => seen.add(call.state);
      call.stateNotifier.addListener(listener);
      await call.handleSignal(_offer('c6'));
      await call.handleSignal({'type': 'call_ended', 'callId': 'c6'});
      call.stateNotifier.removeListener(listener);
      expect(seen, [CallState.incoming, CallState.idle]);
    });
  });
}
