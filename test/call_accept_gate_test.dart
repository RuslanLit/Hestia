import 'package:flutter_test/flutter_test.dart';
import 'package:hestia/services/call_accept_gate.dart';

void main() {
  test('consume matches only the awaited call and then forgets it', () {
    final gate = CallAcceptGate();
    gate.expect('call-1', onFailed: () => fail('must not fail'));
    expect(gate.pendingCallId, 'call-1');
    expect(gate.consume('other'), isFalse);
    expect(gate.pendingCallId, 'call-1');
    expect(gate.consume('call-1'), isTrue);
    expect(gate.pendingCallId, isNull);
    expect(gate.consume('call-1'), isFalse);
  });

  test('times out and reports once', () async {
    final gate = CallAcceptGate();
    var failures = 0;
    gate.expect(
      'call-1',
      timeout: const Duration(milliseconds: 30),
      onFailed: () => failures += 1,
    );
    await Future<void>.delayed(const Duration(milliseconds: 120));
    expect(failures, 1);
    expect(gate.pendingCallId, isNull);
    expect(gate.consume('call-1'), isFalse);
  });

  test('a consumed call never reports a timeout', () async {
    final gate = CallAcceptGate();
    var failures = 0;
    gate.expect(
      'call-1',
      timeout: const Duration(milliseconds: 30),
      onFailed: () => failures += 1,
    );
    expect(gate.consume('call-1'), isTrue);
    await Future<void>.delayed(const Duration(milliseconds: 100));
    expect(failures, 0);
  });

  test('fail reports for the awaited call, ignores another call', () {
    final gate = CallAcceptGate();
    var failures = 0;
    gate.expect('call-1', onFailed: () => failures += 1);
    gate.fail('call-2');
    expect(failures, 0);
    expect(gate.pendingCallId, 'call-1');
    gate.fail('call-1');
    expect(failures, 1);
    gate.fail();
    expect(failures, 1);
  });

  test('a newer call replaces the older one without reporting it', () {
    final gate = CallAcceptGate();
    var first = 0;
    var second = 0;
    gate.expect('call-1', onFailed: () => first += 1);
    gate.expect('call-2', onFailed: () => second += 1);
    expect(gate.pendingCallId, 'call-2');
    gate.fail();
    expect(first, 0);
    expect(second, 1);
  });

  test('cancel drops the wait silently', () async {
    final gate = CallAcceptGate();
    gate.expect(
      'call-1',
      timeout: const Duration(milliseconds: 30),
      onFailed: () => fail('must not fail'),
    );
    gate.cancel();
    await Future<void>.delayed(const Duration(milliseconds: 100));
    expect(gate.pendingCallId, isNull);
  });
}
