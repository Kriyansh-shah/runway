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

/// Settings → Tour: the tour's sound, and playing it again.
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
    }
  }
}

class _Row extends StatelessWidget {
  const _Row({required this.icon, required this.label, required this.onTap});

  final IconData icon;
  final String label;
  final VoidCallback onTap;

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
            const SizedBox(width: 6),
            const Icon(PhIcons.caretRight, size: 16, color: AppColors.muted),
          ],
        ),
      ),
    );
  }
}
