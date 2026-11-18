import 'package:audioplayers/audioplayers.dart';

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
    await _player.setReleaseMode(ReleaseMode.loop);
    await _player.play(AssetSource('audio/ringtone.mp3'));
  }

  @override
  Future<void> stop() => _player.stop();

  @override
  Future<void> dispose() => _player.dispose();
}
