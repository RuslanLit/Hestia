import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hestia/l10n/app_localizations.dart';
import 'package:hestia/models/models.dart';
import 'package:hestia/screens/incoming_call_dialog.dart';
import 'package:hestia/services/call_log.dart';
import 'package:hestia/services/call_service.dart';
import 'package:hestia/services/incoming_call_guard.dart';
import 'package:hestia/services/push_service.dart';
import 'package:hestia/services/ringtone_player.dart';

class FakeRingtone implements RingtonePlayer {
  int starts = 0;
  int stops = 0;
  bool disposed = false;

  bool get ringing => starts > 0 && stops == 0;

  @override
  Future<void> start() async => starts += 1;

  @override
  Future<void> stop() async => stops += 1;

  @override
  Future<void> dispose() async => disposed = true;
}

Map<String, dynamic> _offer(String callId, {bool video = false}) => {
      'type': 'call_offer_init',
      'callId': callId,
      'fromUserId': 'u2',
      'fromNickname': 'Руслан',
      'video': video,
    };

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('IncomingCallGuard', () {
    test('reports once when the call is no longer incoming', () {
      final state = ValueNotifier<CallState>(CallState.incoming);
      var current = 'c1';
      var ended = 0;
      final guard = IncomingCallGuard(
        state: state,
        currentIncomingCallId: () => current,
        callId: 'c1',
        onEnded: () => ended += 1,
      )..start();

      state.value = CallState.connected; // answered
      expect(ended, 1);
      state.value = CallState.idle;
      expect(ended, 1, reason: 'only the first end counts');
      guard.dispose();
    });

    test('state idle ends it', () {
      final state = ValueNotifier<CallState>(CallState.incoming);
      var ended = 0;
      IncomingCallGuard(
        state: state,
        currentIncomingCallId: () => 'c1',
        callId: 'c1',
        onEnded: () => ended += 1,
      ).start();
      state.value = CallState.idle;
      expect(ended, 1);
    });

    test('a different incoming call ends the old dialog', () {
      final state = ValueNotifier<CallState>(CallState.incoming);
      var current = 'c1';
      var ended = 0;
      IncomingCallGuard(
        state: state,
        currentIncomingCallId: () => current,
        callId: 'c1',
        onEnded: () => ended += 1,
      ).start();
      state.value = CallState.idle;
      current = 'c2';
      state.value = CallState.incoming;
      expect(ended, 1);
    });

    test('still ringing: nothing happens, check() is harmless', () {
      final state = ValueNotifier<CallState>(CallState.incoming);
      var ended = 0;
      final guard = IncomingCallGuard(
        state: state,
        currentIncomingCallId: () => 'c1',
        callId: 'c1',
        onEnded: () => ended += 1,
      )..start();
      guard.check();
      expect(ended, 0);
      expect(guard.hasEnded, isFalse);
    });

    test('a call that is already over is noticed by check()', () {
      final state = ValueNotifier<CallState>(CallState.idle);
      var ended = 0;
      IncomingCallGuard(
        state: state,
        currentIncomingCallId: () => null,
        callId: 'c1',
        onEnded: () => ended += 1,
      ).check();
      expect(ended, 1);
    });

    test('after dispose it stays silent', () {
      final state = ValueNotifier<CallState>(CallState.incoming);
      var ended = 0;
      IncomingCallGuard(
        state: state,
        currentIncomingCallId: () => 'c1',
        callId: 'c1',
        onEnded: () => ended += 1,
      )
        ..start()
        ..dispose();
      state.value = CallState.idle;
      expect(ended, 0);
    });
  });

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

  group('IncomingCallDialog', () {
    final call = CallService.instance;

    setUp(() {
      call.ringTimeout = const Duration(seconds: 45);
      call.cancelCallNotification = (id) async {};
      call.showMissedCall = (action) async {};
      call.onCallLogged = null;
      call.sendSignal = (_) {};
    });

    Future<FakeRingtone> showDialogFor(
      WidgetTester tester,
      String callId,
    ) async {
      await call.handleSignal(_offer(callId));
      final ringtone = FakeRingtone();
      await tester.pumpWidget(MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        locale: const Locale('ru'),
        home: Builder(
          builder: (context) => Scaffold(
            body: Center(
              child: ElevatedButton(
                onPressed: () => showDialog<void>(
                  context: context,
                  barrierDismissible: false,
                  builder: (_) => IncomingCallDialog(
                    info: call.incomingCall!,
                    ringtone: ringtone,
                  ),
                ),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      ));
      await tester.tap(find.text('open'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      return ringtone;
    }

    testWidgets('rings while the call is incoming', (tester) async {
      final ringtone = await showDialogFor(tester, 'd1');
      expect(find.byType(IncomingCallDialog), findsOneWidget);
      expect(ringtone.ringing, isTrue);

      call.rejectCall();
      await tester.pumpAndSettle();
    });

    testWidgets('caller hangs up: sound stops and the dialog closes',
        (tester) async {
      final ringtone = await showDialogFor(tester, 'd2');
      expect(ringtone.ringing, isTrue);

      await call.handleSignal({'type': 'call_ended', 'callId': 'd2'});
      await tester.pumpAndSettle();

      expect(ringtone.stops, greaterThan(0));
      expect(ringtone.ringing, isFalse);
      expect(find.byType(IncomingCallDialog), findsNothing);
      expect(ringtone.disposed, isTrue);
    });

    testWidgets('timeout: sound stops and the dialog closes', (tester) async {
      call.ringTimeout = const Duration(seconds: 3);
      final ringtone = await showDialogFor(tester, 'd3');
      expect(ringtone.ringing, isTrue);

      await tester.pump(const Duration(seconds: 4));
      await tester.pumpAndSettle();

      expect(call.state, CallState.idle);
      expect(ringtone.ringing, isFalse);
      expect(find.byType(IncomingCallDialog), findsNothing);
    });

    testWidgets('answered on another device: sound stops, dialog closes',
        (tester) async {
      final ringtone = await showDialogFor(tester, 'd4');
      await call.handleSignal({'type': 'call_handled_elsewhere', 'callId': 'd4'});
      await tester.pumpAndSettle();
      expect(ringtone.ringing, isFalse);
      expect(find.byType(IncomingCallDialog), findsNothing);
    });

    testWidgets('declining closes it once, without errors', (tester) async {
      final ringtone = await showDialogFor(tester, 'd5');
      await tester.tap(find.byIcon(Icons.call_end).first);
      await tester.pumpAndSettle();
      expect(call.state, CallState.idle);
      expect(ringtone.ringing, isFalse);
      expect(find.byType(IncomingCallDialog), findsNothing);
      expect(tester.takeException(), isNull);
    });
  });
}
