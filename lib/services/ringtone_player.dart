import 'package:audioplayers/audioplayers.dart';

import 'auth_diagnostics.dart';

/// The ringing sound of the in-app incoming call dialog. An interface so the
/// dialog can be tested without audio.
abstract class RingtonePlayer {
  Future<void> start();
  Future<void> stop();
  Future<void> dispose();
}

class AssetRingtonePlayer implements RingtonePlayer {
  final AudioPlayer _player = AudioPlayer();

  @override
  Future<void> start() async {
    AuthDiagnostics.event('ringtone (dialog) start requested');
    // Same stream as the call notification (ringtone, not media) and no
    // audio-focus grab, so taking over from the notification neither ducks it
    // nor changes the loudness.
    await _player.setAudioContext(
      AudioContext(
        android: const AudioContextAndroid(
          usageType: AndroidUsageType.notificationRingtone,
          contentType: AndroidContentType.sonification,
          audioFocus: AndroidAudioFocus.none,
        ),
      ),
    );
    await _player.setReleaseMode(ReleaseMode.loop);
    await _player.play(AssetSource('audio/ringtone.mp3'));
    AuthDiagnostics.event('ringtone (dialog) playing');
  }

  @override
  Future<void> stop() {
    AuthDiagnostics.event('ringtone (dialog) stop');
    return _player.stop();
  }

  @override
  Future<void> dispose() => _player.dispose();
}
