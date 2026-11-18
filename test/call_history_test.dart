import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hestia/l10n/app_localizations.dart';
import 'package:hestia/l10n/l10n.dart';
import 'package:hestia/models/models.dart';
import 'package:hestia/services/call_log.dart';

CallLogTracker _outgoing({bool video = false, DateTime? at}) =>
    CallLogTracker()
      ..startOutgoing(
        callId: 'c1',
        peerUserId: 'u2',
        peerNickname: 'Оля',
        video: video,
        now: at ?? DateTime(2026, 11, 18, 12),
      );

CallLogTracker _incoming({bool video = false, DateTime? at}) =>
    CallLogTracker()
      ..startIncoming(
        callId: 'c2',
        peerUserId: 'u2',
        peerNickname: 'Оля',
        video: video,
        now: at ?? DateTime(2026, 11, 18, 12),
      );

void main() {
  final t0 = DateTime(2026, 11, 18, 12);

  group('CallLogTracker outcomes', () {
    test('connected call is completed with its talk time', () {
      final tracker = _outgoing(at: t0);
      tracker.markConnected(now: t0.add(const Duration(seconds: 4)));
      final entry =
          tracker.finish(CallEnd.localHangup, now: t0.add(const Duration(seconds: 155)));
      expect(entry, isNotNull);
      expect(entry!.record.outcome, CallOutcome.completed);
      expect(entry.record.outgoing, isTrue);
      expect(entry.record.durationSeconds, 151);
      expect(entry.callId, 'c1');
      expect(entry.peerUserId, 'u2');
      expect(entry.startedAt, t0);
    });

    test('incoming call that connected counts as incoming completed', () {
      final tracker = _incoming(video: true, at: t0);
      tracker.markConnected(now: t0.add(const Duration(seconds: 2)));
      final entry =
          tracker.finish(CallEnd.remoteHangup, now: t0.add(const Duration(seconds: 62)));
      expect(entry!.record.outcome, CallOutcome.completed);
      expect(entry.record.outgoing, isFalse);
      expect(entry.record.video, isTrue);
      expect(entry.record.durationSeconds, 60);
    });

    test('incoming call hung up by the caller before answer is missed', () {
      final entry = _incoming().finish(CallEnd.remoteHangup);
      expect(entry!.record.outcome, CallOutcome.missed);
      expect(entry.record.outgoing, isFalse);
      expect(entry.record.durationSeconds, 0);
    });

    test('outgoing call with no answer is canceled', () {
      expect(
        _outgoing().finish(CallEnd.localHangup)!.record.outcome,
        CallOutcome.canceled,
      );
      expect(
        _outgoing().finish(CallEnd.unavailable)!.record.outcome,
        CallOutcome.canceled,
      );
    });

    test('rejected calls are declined on both sides', () {
      expect(
        _incoming().finish(CallEnd.rejectedByMe)!.record.outcome,
        CallOutcome.declined,
      );
      expect(
        _outgoing().finish(CallEnd.rejectedByRemote)!.record.outcome,
        CallOutcome.declined,
      );
    });

    test('a connected call stays completed even if it ends with an error', () {
      final tracker = _outgoing(at: t0);
      tracker.markConnected(now: t0.add(const Duration(seconds: 1)));
      final entry =
          tracker.finish(CallEnd.error, now: t0.add(const Duration(seconds: 11)));
      expect(entry!.record.outcome, CallOutcome.completed);
      expect(entry.record.durationSeconds, 10);
    });

    test('finish reports a call only once', () {
      final tracker = _outgoing();
      expect(tracker.finish(CallEnd.localHangup), isNotNull);
      expect(tracker.finish(CallEnd.localHangup), isNull);
      expect(tracker.isTracking, isFalse);
    });

    test('talk time starts at the first connection', () {
      final tracker = _outgoing(at: t0);
      tracker.markConnected(now: t0.add(const Duration(seconds: 5)));
      tracker.markConnected(now: t0.add(const Duration(seconds: 50)));
      final entry =
          tracker.finish(CallEnd.localHangup, now: t0.add(const Duration(seconds: 65)));
      expect(entry!.record.durationSeconds, 60);
    });

    test('nothing is recorded for a call that never started', () {
      final tracker = CallLogTracker();
      tracker.markConnected();
      expect(tracker.finish(CallEnd.error), isNull);
    });
  });

  group('CallRecord storage', () {
    ChatMessage message(CallRecord? call) => ChatMessage(
          id: 'call:c1',
          conversationId: 'a_b',
          peerUserId: 'u2',
          fromUserId: 'u1',
          fromNickname: 'Руслан',
          text: '',
          timestamp: DateTime.utc(2026, 11, 18, 12),
          isMe: true,
          call: call,
        );

    test('a call entry survives JSON (backup and local storage)', () {
      final json = message(const CallRecord(
        outgoing: true,
        video: true,
        outcome: CallOutcome.completed,
        durationSeconds: 151,
      )).toJson();
      final restored = ChatMessage.fromJson(json);
      expect(restored.isCall, isTrue);
      expect(restored.call!.outgoing, isTrue);
      expect(restored.call!.video, isTrue);
      expect(restored.call!.outcome, CallOutcome.completed);
      expect(restored.call!.durationSeconds, 151);
    });

    test('ordinary messages and old data have no call', () {
      final json = message(null).toJson();
      expect(json.containsKey('call'), isFalse);
      expect(ChatMessage.fromJson(json).isCall, isFalse);
    });

    test('a conversation keeps its call entries in time order', () {
      final conversation = Conversation(
        id: 'a_b',
        peerUserId: 'u2',
        peerNickname: 'Оля',
        messages: const [],
      ).copyWithMessage(message(const CallRecord(
        outgoing: true,
        video: false,
        outcome: CallOutcome.canceled,
      )));
      final restored = Conversation.fromJson(conversation.toJson());
      expect(restored.messages.single.call!.outcome, CallOutcome.canceled);
      expect(restored.lastMessage!.id, 'call:c1');
    });

    test('unknown outcomes fall back instead of crashing', () {
      final record = CallRecord.fromJson({'outcome': 'something-new'});
      expect(record.outcome, CallOutcome.canceled);
    });
  });

  group('texts', () {
    test('duration formatting', () {
      expect(formatCallDuration(0), '0:00');
      expect(formatCallDuration(59), '0:59');
      expect(formatCallDuration(151), '2:31');
      expect(formatCallDuration(3723), '1:02:03');
      expect(formatCallDuration(-5), '0:00');
    });

    AppLocalizations l10n(String code) =>
        lookupAppLocalizations(Locale(code));

    test('summary shows direction, kind and time', () {
      const completed = CallRecord(
        outgoing: true,
        video: false,
        outcome: CallOutcome.completed,
        durationSeconds: 151,
      );
      expect(l10n('ru').callRecordSummary(completed), 'Исходящий звонок · 2:31');
      expect(l10n('en').callRecordSummary(completed), 'Outgoing call · 2:31');
      const missedVideo = CallRecord(
        outgoing: false,
        video: true,
        outcome: CallOutcome.missed,
      );
      expect(l10n('ru').callRecordSummary(missedVideo), 'Пропущенный видеозвонок');
    });

    test('every language has all five kinds for voice and video', () {
      for (final code in ['uk', 'ru', 'en', 'pl', 'es', 'cs', 'de']) {
        final texts = <String>{};
        for (final outcome in CallOutcome.values) {
          for (final video in [false, true]) {
            final title = l10n(code).callRecordTitle(CallRecord(
              outgoing: outcome == CallOutcome.completed,
              video: video,
              outcome: outcome,
            ));
            expect(title.trim(), isNotEmpty, reason: '$code $outcome');
            texts.add(title);
          }
        }
        // completed(out) + missed + canceled + declined, voice and video.
        expect(texts.length, 8, reason: '$code titles must differ');
      }
    });

    test('a zero-length completed call shows no time', () {
      const record = CallRecord(
        outgoing: false,
        video: false,
        outcome: CallOutcome.completed,
      );
      expect(l10n('en').callRecordSummary(record), 'Incoming call');
    });
  });
}
