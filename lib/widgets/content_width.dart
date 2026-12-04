import 'dart:math' as math;

import 'package:flutter/widgets.dart';

/// The widest a tab's content gets. Phones are narrower, so they're
/// unchanged; on iPad and in landscape the content sits in the middle
/// instead of stretching edge to edge.
const maxContentWidth = 640.0;

/// Centers [child] at no more than [maxContentWidth], keeping the full
/// height. The space either side already clears a notch or sensor
/// housing, so that side's safe-area inset is dropped.
class ContentWidth extends StatelessWidget {
  const ContentWidth({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final side = math.max(
          0.0,
          (constraints.maxWidth - maxContentWidth) / 2,
        );
        if (side == 0) return child;
        final insets = MediaQuery.paddingOf(context);
        return Padding(
          padding: EdgeInsets.symmetric(horizontal: side),
          child: MediaQuery.removePadding(
            context: context,
            removeLeft: side >= insets.left,
            removeRight: side >= insets.right,
            child: child,
          ),
        );
      },
    );
  }
}
