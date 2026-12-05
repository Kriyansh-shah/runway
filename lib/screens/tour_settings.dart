import 'package:flutter/material.dart';

import '../app/app_state.dart';
import '../app/theme.dart';
import '../widgets/glass.dart';
import '../widgets/ph_icons.dart';
import '../widgets/pressable.dart';

/// Settings → Tour: play the first-run tour again.
class TourSettingsCard extends StatelessWidget {
  const TourSettingsCard({super.key});

  @override
  Widget build(BuildContext context) {
    final state = AppScope.of(context);
    return GlassCard(
      child: Pressable(
        onTap: () {
          state.tourRequested.value = true;
          Navigator.of(context).popUntil((r) => r.isFirst);
        },
        scale: 0.98,
        semanticLabel: 'Show the tour again',
        child: Row(
          children: [
            const Icon(PhIcons.sparkle, size: 20, color: AppColors.text),
            const SizedBox(width: 12),
            Expanded(
              child: Text(
                'Show the tour again',
                style: AppText.body.copyWith(fontWeight: FontWeight.w600),
              ),
            ),
            const Icon(PhIcons.caretRight, size: 16, color: AppColors.muted),
          ],
        ),
      ),
    );
  }
}
