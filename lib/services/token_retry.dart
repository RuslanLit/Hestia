import 'dart:async';

/// Asks for the push token until there is one.
///
/// A failure (no network, Google services unreachable) is retried after a
/// growing pause, the last one repeating. [retryNow] skips the pause: used
/// when the network is back or the app returns to the screen.
class TokenRetry {
  TokenRetry({
    required this.fetch,
    required this.onToken,
    required this.onFailure,
    this.delays = const [
      Duration(seconds: 15),
      Duration(minutes: 1),
      Duration(minutes: 5),
      Duration(minutes: 15),
      Duration(hours: 1),
    ],
    this.timeout = const Duration(seconds: 30),
  });

  final Future<String?> Function() fetch;
  final void Function(String token) onToken;
  final void Function(int attempt, Object reason) onFailure;
  final List<Duration> delays;
  final Duration timeout;

  Timer? _timer;
  Future<void>? _running;
  int _failures = 0;

  /// One attempt now. A second call while one is running joins it.
  Future<void> retryNow() => _running ??= _attempt().whenComplete(() {
        _running = null;
      });

  /// No further attempts (a token arrived some other way).
  void stop() {
    _timer?.cancel();
    _timer = null;
    _failures = 0;
  }

  Future<void> _attempt() async {
    _timer?.cancel();
    _timer = null;
    Object reason = 'empty token';
    try {
      final token = await fetch().timeout(timeout);
      if (token != null && token.isNotEmpty) {
        _failures = 0;
        onToken(token);
        return;
      }
    } catch (error) {
      reason = error;
    }
    final delay = delays[_failures < delays.length ? _failures : delays.length - 1];
    _failures += 1;
    onFailure(_failures, reason);
    _timer = Timer(delay, () => unawaited(retryNow()));
  }
}
