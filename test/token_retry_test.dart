import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:hestia/services/token_retry.dart';

void main() {
  late List<Object> results;
  late List<String> tokens;
  late int calls;
  late TokenRetry retry;

  void setUpRetry(List<Object> answers) {
    results = answers;
    tokens = [];
    calls = 0;
    retry = TokenRetry(
      fetch: () async {
        final next = results[calls < results.length ? calls : results.length - 1];
        calls += 1;
        if (next is String) return next;
        throw next;
      },
      onToken: tokens.add,
      onFailure: (_, __) {},
      delays: const [Duration(seconds: 10), Duration(seconds: 60)],
    );
  }

  final unavailable = Exception('SERVICE_NOT_AVAILABLE');

  testWidgets('retries with a growing pause until a token arrives',
      (tester) async {
    setUpRetry([unavailable, unavailable, unavailable, 'token-1']);
    await retry.retryNow();
    expect(calls, 1);

    await tester.pump(const Duration(seconds: 9));
    expect(calls, 1);
    await tester.pump(const Duration(seconds: 1));
    expect(calls, 2);

    await tester.pump(const Duration(seconds: 59));
    expect(calls, 2);
    await tester.pump(const Duration(seconds: 1));
    expect(calls, 3);
    // The last pause repeats.
    await tester.pump(const Duration(seconds: 60));
    expect(calls, 4);
    expect(tokens, ['token-1']);

    await tester.pump(const Duration(hours: 5));
    expect(calls, 4, reason: 'nothing more after success');
  });

  testWidgets('retryNow (network back) does not wait for the pause',
      (tester) async {
    setUpRetry([unavailable, 'token-2']);
    await retry.retryNow();
    await retry.retryNow();
    expect(tokens, ['token-2']);
    await tester.pump(const Duration(hours: 1));
    expect(calls, 2, reason: 'the pending timer was dropped');
  });

  testWidgets('an empty token and a hanging request count as failures',
      (tester) async {
    var calls = 0;
    final reasons = <Object>[];
    final hanging = Completer<String?>();
    final retry = TokenRetry(
      fetch: () => ++calls == 1 ? Future.value('') : hanging.future,
      onToken: (_) => fail('no token expected'),
      onFailure: (_, reason) => reasons.add(reason),
      delays: const [Duration(seconds: 10)],
      timeout: const Duration(seconds: 30),
    );
    await retry.retryNow();
    await tester.pump(const Duration(seconds: 10));
    final joined = retry.retryNow();
    expect(calls, 2, reason: 'no second request while one is running');
    await tester.pump(const Duration(seconds: 30));
    await joined;
    expect(reasons.last, isA<TimeoutException>());
    retry.stop();
  });
}
