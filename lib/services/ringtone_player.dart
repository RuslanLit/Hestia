/// The ringing sound of the in-app incoming call dialog. An interface so the
/// dialog can be tested without audio.
///
/// In the app a call rings from ONE source only: its notification (channel
/// sound with the ringtone audio attributes, repeated until the notification
/// is removed). The dialog and the call screen play nothing themselves, so
/// there is no second sound to hand over to and nothing to jump or duck.
abstract class RingtonePlayer {
  Future<void> start();
  Future<void> stop();
  Future<void> dispose();
}

/// What the dialog uses in the app: plays nothing.
class SilentRingtonePlayer implements RingtonePlayer {
  const SilentRingtonePlayer();

  @override
  Future<void> start() async {}

  @override
  Future<void> stop() async {}

  @override
  Future<void> dispose() async {}
}
