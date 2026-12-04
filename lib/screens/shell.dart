import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../app/app_state.dart';
import '../app/features.dart';
import '../app/models.dart';
import '../app/purchase_link.dart';
import '../app/theme.dart';
import '../widgets/aurora_background.dart';
import '../widgets/celebrations.dart';
import '../widgets/content_width.dart';
import '../widgets/glass.dart';
import '../widgets/pressable.dart';
import 'coach_screen.dart';
import 'first_run_tour.dart';
import 'home_screen.dart';
import 'quick_add_sheet.dart';
import 'recap_sheet.dart';
import 'savings_screen.dart';
import 'squad_screen.dart';
import '../widgets/ph_icons.dart';

/// Height of the floating nav bar (excluding the safe-area inset).
const navBarHeight = 68.0;

/// Bottom padding scrollable screens need so content clears the nav bar.
double navClearance(BuildContext context) =>
    navBarHeight + MediaQuery.paddingOf(context).bottom + 28;

class Shell extends StatefulWidget {
  const Shell({super.key});

  @override
  State<Shell> createState() => _ShellState();
}

class _ShellState extends State<Shell> {
  int _tab = 0;
  final _visited = <int>{0};

  static const _screens = [
    HomeScreen(),
    SavingsScreen(),
    CoachScreen(),
    SquadScreen(),
  ];

  late final ValueNotifier<ApplePayPurchase?> _purchases;
  late final ValueNotifier<Recap?> _recaps;
  late final ValueNotifier<int?> _tabs;
  late final ValueNotifier<bool> _voiceAdds;
  late final ValueNotifier<bool> _quickAdds;
  late final ValueNotifier<bool> _billOffers;
  late final ValueNotifier<bool> _tourRequests;

  /// The tour is on screen; true when it's the first time it's offered.
  bool? _tourFirstTime;

  @override
  void initState() {
    super.initState();
    // A purchase or recap may have arrived during login, setup or the
    // intro; open it once Home is on screen, and any later ones as they
    // come in.
    final state = AppScope.read(context);
    _purchases = state.pendingPurchase..addListener(_openPurchase);
    _recaps = state.pendingRecap..addListener(_openRecap);
    _tabs = state.requestedTab..addListener(_openTab);
    _voiceAdds = state.voiceAddRequested..addListener(_openVoiceAdd);
    _quickAdds = state.quickAddRequested..addListener(_openPlainQuickAdd);
    _billOffers = state.offerBillReminders..addListener(_offerBillReminders);
    _tourRequests = state.tourRequested..addListener(_replayTour);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _openPurchase();
      _openVoiceAdd();
      _openPlainQuickAdd();
      _openRecap();
      _offerTour();
    });
  }

  @override
  void dispose() {
    _purchases.removeListener(_openPurchase);
    _recaps.removeListener(_openRecap);
    _tabs.removeListener(_openTab);
    _voiceAdds.removeListener(_openVoiceAdd);
    _quickAdds.removeListener(_openPlainQuickAdd);
    _billOffers.removeListener(_offerBillReminders);
    _tourRequests.removeListener(_replayTour);
    super.dispose();
  }

  /// First time on Home (or the launch after "Maybe later"): the tour.
  Future<void> _offerTour() async {
    final progress = await AppScope.read(context).tourProgress();
    if (progress == TourProgress.seen || !mounted) return;
    // Let Home's entrance play first.
    await Future<void>.delayed(const Duration(milliseconds: 700));
    if (!mounted || _tourFirstTime != null) return;
    // Something opened over Home (a recap, Quick Add): next launch then.
    if (!(ModalRoute.of(context)?.isCurrent ?? true)) return;
    _startTour(firstTime: progress == TourProgress.notSeen);
  }

  /// "Show the tour again" in Settings.
  void _replayTour() {
    if (!_tourRequests.value || !mounted) return;
    _tourRequests.value = false;
    _startTour(firstTime: false);
  }

  void _startTour({required bool firstTime}) {
    _select(0, haptic: false);
    setState(() => _tourFirstTime = firstTime);
  }

  void _endTour(TourProgress progress) {
    AppScope.read(context).tourEnded(progress);
    setState(() => _tourFirstTime = null);
  }

  void _openTab() {
    final tab = _tabs.value;
    if (tab == null || !mounted) return;
    _tabs.value = null;
    _select(tab);
  }

  void _openRecap() {
    final recap = _recaps.value;
    if (recap == null || !mounted) return;
    _recaps.value = null;
    _select(0, haptic: false);
    AppScope.read(context).recapShown(recap.ended);
    showRecapSheet(context, recap);
  }

  void _openPurchase() {
    final purchase = _purchases.value;
    if (purchase == null || !mounted) return;
    _purchases.value = null;
    _openQuickAdd(purchase: purchase);
  }

  void _openVoiceAdd() {
    if (!_voiceAdds.value || !mounted) return;
    _voiceAdds.value = false;
    _openQuickAdd(listen: true);
  }

  /// From the evening check-in reminder.
  void _openPlainQuickAdd() {
    if (!_quickAdds.value || !mounted) return;
    _quickAdds.value = false;
    _openQuickAdd();
  }

  /// After the first big cost: "Remind me the day before?"
  void _offerBillReminders() {
    if (!_billOffers.value || !mounted) return;
    _billOffers.value = false;
    final state = AppScope.read(context);
    final messenger = ScaffoldMessenger.of(context);
    final margin = EdgeInsets.fromLTRB(16, 0, 16, navClearance(context));
    messenger
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: const Text('Want a reminder the day before it\'s due?'),
          margin: margin,
          duration: const Duration(seconds: 8),
          action: SnackBarAction(
            label: 'Remind me',
            onPressed: () async {
              final on = await state.setReminders(
                state.reminders.copyWith(bills: true),
              );
              messenger.showSnackBar(
                SnackBar(
                  margin: margin,
                  content: Text(
                    on
                        ? 'Bill reminders are on. Change them in Settings.'
                        : 'Notifications are off for Runway. Allow them in '
                              'your phone\'s Settings.',
                  ),
                ),
              );
            },
          ),
        ),
      );
  }

  void _select(int tab, {bool haptic = true}) {
    if (tab == _tab) return;
    // The fourth tab (3), Squad or Friends, can be switched off.
    if (tab == 3 && !Features.socialTab) return;
    if (haptic) HapticFeedback.selectionClick();
    setState(() {
      _tab = tab;
      _visited.add(tab);
    });
  }

  /// After logging: jump to Home and toss a coin from the Log button into
  /// the ring.
  Future<void> _openQuickAdd({
    ApplePayPurchase? purchase,
    bool listen = false,
  }) async {
    final from = await showQuickAddSheet(
      context,
      purchase: purchase,
      listen: listen,
    );
    if (from == null || !mounted) return;
    _select(0, haptic: false);
    await Future<void>.delayed(Motion.fast);
    if (mounted) flyCoinToRing(context, from: from);
  }

  /// The nav bar's distance from each side: clear of a notch in
  /// landscape, and no wider than the tabs' content on iPad.
  ({double left, double right}) _navSides(BuildContext context) {
    final insets = MediaQuery.paddingOf(context);
    final width = MediaQuery.sizeOf(context).width;
    final left = 16 + insets.left;
    final right = 16 + insets.right;
    final extra = math.max(
      0.0,
      (width - left - right - (maxContentWidth - 32)) / 2,
    );
    return (left: left + extra, right: right + extra);
  }

  @override
  Widget build(BuildContext context) {
    final navSides = _navSides(context);
    return Scaffold(
      resizeToAvoidBottomInset: false,
      body: AuroraBackground(
        child: Stack(
          children: [
            // Every visited tab stays mounted, so scroll positions and chat
            // history survive switching. Inactive tabs stop ticking.
            for (var i = 0; i < _screens.length; i++)
              _TabLayer(
                active: i == _tab,
                direction: i < _tab ? -1 : 1,
                child: _visited.contains(i)
                    ? ContentWidth(child: _screens[i])
                    : const SizedBox.shrink(),
              ),
            Positioned(
              left: navSides.left,
              right: navSides.right,
              bottom: MediaQuery.paddingOf(context).bottom + 10,
              child: _NavBar(
                current: _tab,
                onSelect: _select,
                onAdd: _openQuickAdd,
              ),
            ),
            if (_tourFirstTime case final firstTime?)
              Positioned.fill(
                child: FirstRunTour(firstTime: firstTime, onDone: _endTour),
              ),
          ],
        ),
      ),
    );
  }
}

class _TabLayer extends StatelessWidget {
  const _TabLayer({
    required this.active,
    required this.direction,
    required this.child,
  });

  final bool active;
  final int direction;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return Positioned.fill(
      child: IgnorePointer(
        ignoring: !active,
        // The fade/slide must live *outside* TickerMode: a disabled ticker
        // would freeze the fade-out and leave the old tab visible.
        child: AnimatedSlide(
          offset: active ? Offset.zero : Offset(0.04 * direction, 0),
          duration: Motion.med,
          curve: Motion.out,
          child: AnimatedOpacity(
            opacity: active ? 1 : 0,
            duration: Motion.med,
            curve: Motion.out,
            // Inactive tabs stop their own ambient animations (pet, etc.).
            child: TickerMode(enabled: active, child: child),
          ),
        ),
      ),
    );
  }
}

class _NavBar extends StatelessWidget {
  const _NavBar({
    required this.current,
    required this.onSelect,
    required this.onAdd,
  });

  final int current;
  final ValueChanged<int> onSelect;
  final VoidCallback onAdd;

  /// Nav slots left to right: Home, Savings, (+), Coach, and Squad or
  /// Friends when switched on.
  static const _slotOfTab = [0, 1, 3, 4];

  @override
  Widget build(BuildContext context) {
    final slot = _slotOfTab[current];
    final lastSlot = Features.socialTab ? 4 : 3;
    return FrostedGlass(
      borderRadius: BorderRadius.circular(30),
      child: SizedBox(
        height: navBarHeight,
        child: Stack(
          children: [
            // Soft lime pill that glides to the selected tab.
            Positioned.fill(
              child: Padding(
                padding: const EdgeInsets.all(7),
                child: AnimatedAlign(
                  alignment: Alignment(-1 + 2 * slot / lastSlot, 0),
                  duration: Motion.med,
                  curve: Motion.spring,
                  child: FractionallySizedBox(
                    widthFactor: 1 / (lastSlot + 1),
                    heightFactor: 1,
                    child: Center(
                      child: Container(
                        width: 64,
                        decoration: BoxDecoration(
                          color: AppColors.lime.withValues(alpha: 0.12),
                          borderRadius: BorderRadius.circular(22),
                          border: Border.all(
                            color: AppColors.lime.withValues(alpha: 0.28),
                          ),
                          boxShadow: [
                            BoxShadow(
                              color: AppColors.lime.withValues(alpha: 0.12),
                              blurRadius: 16,
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
            Row(
              children: [
                _NavItem(
                  icon: PhIcons.house,
                  activeIcon: PhIcons.houseFill,
                  label: 'Home',
                  active: current == 0,
                  onTap: () => onSelect(0),
                ),
                _NavItem(
                  key: tourSavingsKey,
                  icon: PhIcons.piggyBank,
                  activeIcon: PhIcons.piggyBankFill,
                  label: 'Savings',
                  active: current == 1,
                  onTap: () => onSelect(1),
                ),
                Expanded(
                  child: Center(
                    child: _AddButton(key: tourAddKey, onTap: onAdd),
                  ),
                ),
                _NavItem(
                  key: tourCoachKey,
                  icon: PhIcons.sparkle,
                  activeIcon: PhIcons.sparkleFill,
                  label: 'Coach',
                  active: current == 2,
                  onTap: () => onSelect(2),
                ),
                if (Features.socialTab)
                  _NavItem(
                    key: tourSocialKey,
                    icon: PhIcons.usersThree,
                    activeIcon: PhIcons.usersThreeFill,
                    label: Features.squad ? 'Squad' : 'Friends',
                    active: current == 3,
                    onTap: () => onSelect(3),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _NavItem extends StatelessWidget {
  const _NavItem({
    super.key,
    required this.icon,
    required this.activeIcon,
    required this.label,
    required this.active,
    required this.onTap,
  });

  final IconData icon;
  final IconData activeIcon;
  final String label;
  final bool active;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final color = active ? AppColors.lime : AppColors.muted;
    return Expanded(
      child: Pressable(
        onTap: onTap,
        semanticLabel: label,
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            // Outline → filled morph with a little pop.
            AnimatedSwitcher(
              duration: Motion.med,
              switchInCurve: Motion.spring,
              switchOutCurve: Motion.out,
              transitionBuilder: (child, a) => ScaleTransition(
                scale: Tween(begin: 0.6, end: 1.0).animate(a),
                child: FadeTransition(opacity: a, child: child),
              ),
              child: Icon(
                active ? activeIcon : icon,
                key: ValueKey(active),
                size: 25,
                color: color,
              ),
            ),
            const SizedBox(height: 3),
            AnimatedDefaultTextStyle(
              duration: Motion.fast,
              style: AppText.caption.copyWith(
                color: color,
                letterSpacing: 0,
                fontWeight: active ? FontWeight.w700 : FontWeight.w600,
              ),
              child: Text(label),
            ),
          ],
        ),
      ),
    );
  }
}

class _AddButton extends StatelessWidget {
  const _AddButton({super.key, required this.onTap});
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Pressable(
      onTap: onTap,
      scale: 0.88,
      semanticLabel: 'Add expense',
      child: Container(
        width: 52,
        height: 52,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          gradient: AppGradients.brand,
          boxShadow: [
            BoxShadow(
              color: AppColors.lime.withValues(alpha: 0.35),
              blurRadius: 20,
              offset: const Offset(0, 6),
            ),
          ],
        ),
        child: const Icon(PhIcons.plusBold, color: AppColors.onLime, size: 26),
      ),
    );
  }
}
