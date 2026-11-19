import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../app/app_state.dart';
import '../app/models.dart';
import '../app/theme.dart';
import '../app/tour_audio.dart';
import '../widgets/expense_inputs.dart';
import '../widgets/glass.dart';
import '../widgets/ph_icons.dart';
import '../widgets/pressable.dart';

const _sample =
    'Hi, I\'m Mochi! Spend under your number, and your money lasts.';

/// Settings → Tour: the tour's sound, Mochi's voice, and playing it again.
class TourSettingsCard extends StatelessWidget {
  const TourSettingsCard({super.key});

  @override
  Widget build(BuildContext context) {
    final state = AppScope.of(context);
    final settings = state.tourSound;
    final audio = state.tourAudio;
    return GlassCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (audio.supported) ...[
            const FieldLabel('Sound'),
            Row(
              children: [
                for (final s in TourSound.values) ...[
                  if (s != TourSound.values.first) const SizedBox(width: 8),
                  Expanded(
                    child: ChoiceChipPill(
                      selected: s == settings.sound,
                      color: AppColors.lime,
                      onTap: () => _choose(state, s),
                      child: Text(
                        s.label,
                        textAlign: TextAlign.center,
                        maxLines: 2,
                      ),
                    ),
                  ),
                ],
              ],
            ),
            if (settings.sound == TourSound.voice)
              _Row(
                icon: PhIcons.speakerHigh,
                label: 'Mochi\'s voice',
                trailing: _VoiceName(id: settings.voice),
                onTap: () => showVoicePicker(context),
              ),
            Divider(height: 24, color: AppColors.hairline),
          ],
          _Row(
            icon: PhIcons.sparkle,
            label: 'Show the tour again',
            onTap: () {
              state.tourAudio.stop();
              state.tourRequested.value = true;
              Navigator.of(context).popUntil((r) => r.isFirst);
            },
          ),
        ],
      ),
    );
  }

  void _choose(AppState state, TourSound sound) {
    HapticFeedback.selectionClick();
    state.setTourSound(state.tourSound.copyWith(sound: sound));
    final audio = state.tourAudio;
    switch (sound) {
      case TourSound.off:
        audio.stop();
      case TourSound.chimes:
        audio.stop();
        audio.cue(TourCue.chime);
      case TourSound.voice:
        audio.cue(TourCue.chime);
        audio.say(_sample, voice: state.tourSound.voice);
    }
  }
}

class _Row extends StatelessWidget {
  const _Row({
    required this.icon,
    required this.label,
    required this.onTap,
    this.trailing,
  });

  final IconData icon;
  final String label;
  final VoidCallback onTap;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    return Pressable(
      onTap: onTap,
      scale: 0.98,
      semanticLabel: label,
      child: Padding(
        padding: const EdgeInsets.only(top: 14, bottom: 2),
        child: Row(
          children: [
            Icon(icon, size: 20, color: AppColors.text),
            const SizedBox(width: 12),
            Expanded(
              child: Text(
                label,
                style: AppText.body.copyWith(fontWeight: FontWeight.w600),
              ),
            ),
            if (trailing case final trailing?) ...[
              const SizedBox(width: 12),
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 120),
                child: trailing,
              ),
            ],
            const SizedBox(width: 6),
            const Icon(PhIcons.caretRight, size: 16, color: AppColors.muted),
          ],
        ),
      ),
    );
  }
}

/// The chosen voice's name, or the one used when none was chosen.
class _VoiceName extends StatelessWidget {
  const _VoiceName({required this.id});
  final String? id;

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<List<TourVoice>>(
      future: AppScope.read(context).tourAudio.voices(),
      builder: (context, snap) {
        final voices = snap.data ?? const <TourVoice>[];
        final voice =
            voices.where((v) => v.id == id).firstOrNull ?? voices.firstOrNull;
        return Text(
          voice?.name ?? '',
          style: AppText.label,
          overflow: TextOverflow.ellipsis,
        );
      },
    );
  }
}

/// Every English voice on the phone; tap one to hear it and use it.
Future<void> showVoicePicker(BuildContext context) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    backgroundColor: Colors.transparent,
    barrierColor: Colors.black.withValues(alpha: 0.55),
    elevation: 0,
    builder: (context) => ConstrainedBox(
      constraints: BoxConstraints(
        maxHeight: MediaQuery.sizeOf(context).height * 0.8,
      ),
      child: const _VoicePicker(),
    ),
  );
}

class _VoicePicker extends StatefulWidget {
  const _VoicePicker();

  @override
  State<_VoicePicker> createState() => _VoicePickerState();
}

class _VoicePickerState extends State<_VoicePicker> {
  late final _voices = AppScope.read(context).tourAudio.voices();

  @override
  Widget build(BuildContext context) {
    final state = AppScope.of(context);
    return FutureBuilder<List<TourVoice>>(
      future: _voices,
      builder: (context, snap) {
        final voices = snap.data;
        final chosen = state.tourSound.voice ?? voices?.firstOrNull?.id;
        return SheetFrame(
          children: [
            Text(
              'Mochi\'s voice',
              style: AppText.heading,
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 6),
            Text(
              'Tap a voice to hear it. Enhanced and Premium voices sound '
              'the most natural; download more in your phone\'s Settings → '
              'Accessibility → Spoken Content → Voices.',
              style: AppText.label,
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 16),
            if (voices == null)
              const Padding(
                padding: EdgeInsets.all(24),
                child: Center(child: CircularProgressIndicator()),
              )
            else if (voices.isEmpty)
              Text(
                'No English voices on this phone.',
                style: AppText.body,
                textAlign: TextAlign.center,
              )
            else
              for (final v in voices)
                Pressable(
                  onTap: () {
                    HapticFeedback.selectionClick();
                    state.setTourSound(state.tourSound.copyWith(voice: v.id));
                    state.tourAudio.say(_sample, voice: v.id);
                  },
                  scale: 0.98,
                  semanticLabel: '${v.name}, ${v.locale}',
                  child: Container(
                    margin: const EdgeInsets.only(bottom: 8),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 16,
                      vertical: 12,
                    ),
                    decoration: BoxDecoration(
                      color: v.id == chosen
                          ? AppColors.lime.withValues(alpha: 0.12)
                          : AppColors.glass,
                      borderRadius: BorderRadius.circular(16),
                      border: Border.all(
                        color: v.id == chosen
                            ? AppColors.lime.withValues(alpha: 0.6)
                            : AppColors.hairline,
                      ),
                    ),
                    child: Row(
                      children: [
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                v.name,
                                style: AppText.body.copyWith(
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                              Text(
                                [
                                  if (v.qualityLabel.isNotEmpty) v.qualityLabel,
                                  v.locale,
                                ].join(' · '),
                                style: AppText.caption.copyWith(
                                  letterSpacing: 0,
                                ),
                              ),
                            ],
                          ),
                        ),
                        if (v.id == chosen)
                          const Icon(
                            Icons.check_rounded,
                            color: AppColors.lime,
                            size: 20,
                          ),
                      ],
                    ),
                  ),
                ),
          ],
        );
      },
    );
  }
}
