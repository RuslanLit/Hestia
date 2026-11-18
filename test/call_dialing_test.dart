import 'package:flutter_test/flutter_test.dart';
import 'package:hestia/models/models.dart';
import 'package:hestia/services/call_log.dart';
import 'package:hestia/services/call_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final call = CallService.instance;
  final sent = <Map<String, dynamic>>[];
  final errors = <String>[];
  final logged = <CallLogEntry>[];
  var noAnswer = 0;

  List<Map<String, dynamic>> ended() =>
      sent.where((m) => m['type'] == 'call_ended').toList();

  setUp(() {
    sent.clear();
    errors.clear();
    logged.clear();
    noAnswer = 0;
    call.dialTimeout = CallService.dialTimeoutDefault;
    call.iceConnectionTimeout = const Duration(seconds: 25);
    call.ringTimeout = const Duration(seconds: 45);
    call.sendSignal = sent.add;
    call.onError = errors.add;
    call.onNoAnswer = () => noAnswer += 1;
    call.onCallLogged = logged.add;
    call.onIncomingCall = null;
    call.onAutoAcceptCall = null;
    call.cancelCallNotification = (_) async {};
    call.showMissedCall = (_) async {};
    // Native WebRTC is not available in tests.
    call.initPeerConnectionOverride = ({required isOffer, required video}) async {};
  });

  tearDown(() async {
    call.endCall();
    call.rejectCall();
    await call.handleSignal({'type': 'call_ended', 'callId': 'cleanup'});
    call.initPeerConnectionOverride = null;
    call.onError = null;
    call.onNoAnswer = null;
  });

  testWidgets('dialing: 25 s without an answer does NOT end the call',
      (tester) async {
    await call.startCall('u2', 'Оля');
    expect(call.state, CallState.calling);
    expect(sent.single['type'], 'call_offer_init');

    await tester.pump(const Duration(seconds: 26));

    expect(call.state, CallState.calling, reason: 'still ringing');
    expect(errors, isEmpty, reason: 'no connection error while ringing');
    expect(ended(), isEmpty);
    expect(noAnswer, 0);
    call.endCall(); // leave no timer behind
  });

  testWidgets('dialing: 45 s without an answer sends call_ended and says '
      '"no answer"', (tester) async {
    await call.startCall('u2', 'Оля', video: true);
    final callId = sent.single['callId'];

    await tester.pump(const Duration(seconds: 46));

    expect(call.state, CallState.idle);
    expect(ended().length, 1);
    expect(ended().single['callId'], callId);
    expect(ended().single['toUserId'], 'u2');
    expect(ended().single['reason'], 'timeout');
    expect(noAnswer, 1);
    expect(errors, isEmpty, reason: 'not an error');
    expect(logged.single.record.outcome, CallOutcome.canceled);
    expect(logged.single.record.outgoing, isTrue);
    expect(logged.single.record.video, isTrue);
  });

  testWidgets('dialing: an error after the offer was sent tells the other '
      'phone', (tester) async {
    await call.startCall('u2', 'Оля');
    final callId = sent.single['callId'];

    call.debugFailActiveCall('boom');

    expect(call.state, CallState.idle);
    expect(errors, ['boom']);
    expect(ended().single['callId'], callId);
    expect(ended().single['reason'], 'error');

    // ...and never twice.
    call.endCall();
    expect(ended().length, 1);
    await tester.pump(const Duration(seconds: 60));
    expect(ended().length, 1);
  });

  testWidgets('hanging up while dialing sends call_ended once',
      (tester) async {
    await call.startCall('u2', 'Оля');
    call.endCall();
    call.endCall();
    expect(ended().length, 1);
    expect(ended().single.containsKey('reason'), isFalse);
    expect(call.state, CallState.idle);
    await tester.pump(const Duration(seconds: 60));
    expect(noAnswer, 0, reason: 'the dial timer died with the call');
  });

  testWidgets('a failure before the offer was sent needs no call_ended',
      (tester) async {
    call.initPeerConnectionOverride =
        ({required isOffer, required video}) async => throw StateError('mic');
    await call.startCall('u2', 'Оля');
    expect(call.state, CallState.idle);
    expect(errors.single, contains('mic'));
    expect(sent, isEmpty);
  });

  testWidgets('answered: the timer is cancelled, the call stays up',
      (tester) async {
    await call.startCall('u2', 'Оля');
    final callId = sent.single['callId'];
    await call.handleSignal({'type': 'call_accepted', 'callId': callId});
    expect(call.state, CallState.connected);

    // The 45 s dial timer must be gone; only the 25 s ICE deadline remains.
    await tester.pump(const Duration(seconds: 24));
    expect(call.state, CallState.connected);
    expect(noAnswer, 0);
    call.endCall(); // leave no timer behind
  });

  testWidgets('caller: answered but media never connects in 25 s: '
      'connection error as before', (tester) async {
    await call.startCall('u2', 'Оля');
    final callId = sent.single['callId'];
    await call.handleSignal({'type': 'call_accepted', 'callId': callId});

    await tester.pump(const Duration(seconds: 24));
    expect(call.state, CallState.connected, reason: 'not yet');
    await tester.pump(const Duration(seconds: 2));

    expect(call.state, CallState.idle);
    expect(errors.single, contains('Call connection failed'));
    expect(ended().single['callId'], callId);
    expect(noAnswer, 0);
  });

  testWidgets('callee: accepted but media never connects in 25 s: '
      'connection error', (tester) async {
    await call.handleSignal({
      'type': 'call_offer_init',
      'callId': 'in1',
      'fromUserId': 'u2',
      'fromNickname': 'Оля',
      'video': false,
    });
    expect(call.state, CallState.incoming);

    // Ringing for 30 s must not trigger the ICE deadline.
    await tester.pump(const Duration(seconds: 30));
    expect(call.state, CallState.incoming);
    expect(errors, isEmpty);

    await call.acceptCall();
    expect(call.state, CallState.connected);
    expect(sent.any((m) => m['type'] == 'call_accepted'), isTrue);

    await tester.pump(const Duration(seconds: 26));

    expect(call.state, CallState.idle);
    expect(errors.single, contains('Call connection failed'));
    expect(ended().single['callId'], 'in1');
  });

  testWidgets('connected media cancels the ICE deadline', (tester) async {
    await call.startCall('u2', 'Оля');
    final callId = sent.single['callId'];
    await call.handleSignal({'type': 'call_accepted', 'callId': callId});
    call.debugMarkIceConnected();
    await tester.pump(const Duration(seconds: 60));
    expect(call.state, CallState.connected);
    expect(errors, isEmpty);
  });

  testWidgets('the other side hanging up does not echo call_ended back',
      (tester) async {
    await call.startCall('u2', 'Оля');
    final callId = sent.single['callId'];
    await call.handleSignal({'type': 'call_ended', 'callId': callId});
    expect(call.state, CallState.idle);
    expect(ended(), isEmpty);
  });
}
