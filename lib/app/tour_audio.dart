/// Sound for the first-run tour: a soft chime with each tap. On iPhone it
/// stays quiet when the silent switch is on, and mixes with music instead
/// of stopping it.
library;

import 'package:audioplayers/audioplayers.dart';
import 'package:flutter/foundation.dart';

enum TourCue {
  /// A spot lights up.
  chime,

  /// The hello and the goodbye.
  sparkle,
}

abstract interface class TourAudio {
  bool get supported;

  Future<void> cue(TourCue cue);

  Future<void> stop();
}

/// Tests, and anywhere without sound.
class NoTourAudio implements TourAudio {
  const NoTourAudio();

  @override
  bool get supported => false;

  @override
  Future<void> cue(TourCue cue) async {}

  @override
  Future<void> stop() async {}
}

class PluginTourAudio implements TourAudio {
  PluginTourAudio();

  final _player = AudioPlayer();
  bool _ready = false;

  @override
  bool get supported => true;

  Future<void> _setUp() async {
    if (_ready) return;
    _ready = true;
    try {
      // Ambient: silent with the switch, and plays over music.
      await _player.setAudioContext(
        AudioContext(
          iOS: AudioContextIOS(
            category: AVAudioSessionCategory.ambient,
            options: const {AVAudioSessionOptions.mixWithOthers},
          ),
          android: const AudioContextAndroid(
            contentType: AndroidContentType.sonification,
            usageType: AndroidUsageType.assistanceSonification,
            audioFocus: AndroidAudioFocus.none,
          ),
        ),
      );
      await _player.setPlayerMode(PlayerMode.lowLatency);
      await _player.setReleaseMode(ReleaseMode.stop);
    } on Object catch (error) {
      debugPrint('Tour sound setup failed: $error');
    }
  }

  @override
  Future<void> cue(TourCue cue) async {
    await _setUp();
    final file = switch (cue) {
      TourCue.chime => 'sounds/tour_chime.wav',
      TourCue.sparkle => 'sounds/tour_sparkle.wav',
    };
    try {
      await _player.stop();
      await _player.play(AssetSource(file), volume: 0.8);
    } on Object catch (error) {
      debugPrint('Tour chime failed: $error');
    }
  }

  @override
  Future<void> stop() async {
    try {
      await _player.stop();
    } on Object catch (_) {}
  }
}
