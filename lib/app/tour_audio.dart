/// Sound for the first-run tour: soft chimes as each spot lights up, and
/// Mochi reading each step in one of the phone's own voices. On iPhone it
/// all stays quiet when the silent switch is on, and mixes with music
/// instead of stopping it.
library;

import 'package:audioplayers/audioplayers.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_tts/flutter_tts.dart';

enum TourCue {
  /// A spot lights up.
  chime,

  /// The hello and the goodbye.
  sparkle,
}

/// One of the phone's voices.
class TourVoice {
  const TourVoice({
    required this.id,
    required this.name,
    required this.locale,
    this.identifier,
    this.quality = 0,
  });

  /// What [TourAudio.say] takes to pick this voice.
  final String id;
  final String name;
  final String locale;

  /// iPhone's own id for the voice, which picks it exactly.
  final String? identifier;

  /// 0 standard, 1 enhanced, 2 premium (iPhone's downloadable voices).
  final int quality;

  String get qualityLabel => switch (quality) {
    2 => 'Premium',
    1 => 'Enhanced',
    _ => '',
  };
}

abstract interface class TourAudio {
  bool get supported;

  Future<void> cue(TourCue cue);

  /// English voices on this phone, best first.
  Future<List<TourVoice>> voices();

  /// Reads [text] aloud in [voice] (or the best voice), cutting off
  /// whatever was being said.
  Future<void> say(String text, {String? voice});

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
  Future<List<TourVoice>> voices() async => const [];

  @override
  Future<void> say(String text, {String? voice}) async {}

  @override
  Future<void> stop() async {}
}

class PluginTourAudio implements TourAudio {
  PluginTourAudio();

  final _tts = FlutterTts();
  final _player = AudioPlayer();
  bool _ready = false;
  List<TourVoice>? _voices;

  @override
  bool get supported => true;

  /// Novelty and retro voices iPhones ship with ("Bubbles", "Zarvox",
  /// "Grandpa"…). They're jokes or robotic, so they aren't offered.
  static const _skipped = {
    'Albert',
    'Bad News',
    'Bahh',
    'Bells',
    'Boing',
    'Bubbles',
    'Cellos',
    'Good News',
    'Jester',
    'Organ',
    'Superstar',
    'Trinoids',
    'Whisper',
    'Wobble',
    'Zarvox',
    'Fred',
    'Junior',
    'Kathy',
    'Ralph',
    'Eddy',
    'Flo',
    'Grandma',
    'Grandpa',
    'Reed',
    'Rocko',
    'Sandy',
    'Shelley',
  };

  Future<void> _setUp() async {
    if (_ready) return;
    _ready = true;
    try {
      if (!kIsWeb && defaultTargetPlatform == TargetPlatform.iOS) {
        // Ambient: silent with the switch, and plays over music.
        await _tts.setSharedInstance(true);
        await _tts.setIosAudioCategory(IosTextToSpeechAudioCategory.ambient, [
          IosTextToSpeechAudioCategoryOptions.mixWithOthers,
        ]);
      }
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
  Future<List<TourVoice>> voices() async {
    if (_voices case final voices?) return voices;
    await _setUp();
    final found = <TourVoice>[];
    try {
      final raw = await _tts.getVoices as List<dynamic>? ?? const [];
      for (final v in raw.whereType<Map<dynamic, dynamic>>()) {
        final name = '${v['name'] ?? ''}';
        final locale = '${v['locale'] ?? ''}'.replaceAll('_', '-');
        if (name.isEmpty || !locale.toLowerCase().startsWith('en')) continue;
        if (_skipped.contains(name)) continue;
        // Android lists network voices that need a connection; skip them.
        if (name.contains('network')) continue;
        final quality = '${v['quality'] ?? ''}'.toLowerCase();
        final identifier = v['identifier'] as String?;
        found.add(
          TourVoice(
            id: identifier ?? '$name|$locale',
            name: name,
            locale: locale,
            identifier: identifier,
            quality: quality.contains('premium')
                ? 2
                : quality.contains('enhanced')
                ? 1
                : 0,
          ),
        );
      }
    } on Object catch (error) {
      debugPrint('Listing voices failed: $error');
    }
    // Best first, then American English, then by name.
    int us(TourVoice v) => v.locale == 'en-US' ? 0 : 1;
    found.sort(
      (a, b) => b.quality != a.quality
          ? b.quality - a.quality
          : us(a) != us(b)
          ? us(a) - us(b)
          : a.name.compareTo(b.name),
    );
    return _voices = found;
  }

  @override
  Future<void> say(String text, {String? voice}) async {
    await _setUp();
    try {
      await _tts.stop();
      final all = await voices();
      final chosen =
          all.where((v) => v.id == voice).firstOrNull ?? all.firstOrNull;
      if (chosen != null) {
        await _tts.setVoice({
          'name': chosen.name,
          'locale': chosen.locale,
          'identifier': ?chosen.identifier,
        });
      }
      // flutter_tts's normal speed is 0.5 on every platform.
      await _tts.setSpeechRate(0.5);
      await _tts.setPitch(1.1);
      await _tts.speak(text);
    } on Object catch (error) {
      debugPrint('Tour voice failed: $error');
    }
  }

  @override
  Future<void> stop() async {
    try {
      await _tts.stop();
    } on Object catch (_) {}
  }
}
