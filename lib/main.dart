import 'dart:async';

// Apple Pay logging is switched off for now.
// import 'package:app_links/app_links.dart';
import 'package:device_preview/device_preview.dart';
import 'package:device_preview/presets.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:quick_actions/quick_actions.dart';

import 'app/app_state.dart';
import 'app/auth.dart';
import 'app/budget_sync.dart';
import 'app/coach.dart';
import 'app/database.dart';
import 'app/drift_repository.dart';
import 'app/features.dart';
import 'app/local_reminders.dart';
import 'app/format.dart';
import 'app/models.dart';
import 'app/on_device_coach.dart';
import 'app/quick_log.dart';
import 'app/reminders.dart';
import 'app/screen_privacy.dart';
import 'app/squad.dart';
import 'app/supabase_accounts.dart';
import 'app/supabase_budget_backups.dart';
import 'app/spoken_understanding.dart';
import 'app/supabase_squad.dart';
// import 'app/purchase_link.dart';
import 'app/theme.dart';
import 'app/tour_audio.dart';
import 'app/voice_inbox.dart';
import 'screens/launch_intro.dart';
import 'screens/lock_gate.dart';
import 'screens/welcome_screen.dart';
import 'screens/setup_screen.dart';
import 'screens/startup_problem.dart';
import 'widgets/pointer_glow.dart';

Future<void> main() async {
  // On macOS debug builds, show the app inside an iPhone frame. Everywhere
  // else this behaves exactly like WidgetsFlutterBinding.
  DevicePreview.enable(
    enabled:
        kDebugMode && !kIsWeb && defaultTargetPlatform == TargetPlatform.macOS,
  );
  final preview = DevicePreview.maybeController;
  if (preview != null) {
    unawaited(preview.applyPreset(DevicePresets.iPhone16ProMax));
  }

  // Everything is saved in runway.sqlite on this device. On first launch it
  // is filled with demo data once; after that it's your real data. If it
  // can't be opened, a screen says so and offers to try again.
  final (:repository, :data, :user) = await openLocalData(
    () async => DriftBudgetRepository(await RunwayDatabase.onDevice()),
  );
  // Optional Google sign-in (iPhone, Android, web). If it can't start, the
  // app still opens, name-only.
  AccountService accounts = const NoAccounts();
  SquadService squad = const NoSquad();
  BudgetBackupStore backups = const NoBudgetBackups();
  LocalSyncStore? syncStore;
  if (SupabaseAccounts.supported) {
    try {
      // Bounded, so a stuck plugin or network can't leave a blank screen.
      accounts = await SupabaseAccounts.start().timeout(
        const Duration(seconds: 8),
      );
      if (Features.socialTab) squad = const SupabaseSquad();
      backups = const SupabaseBudgetBackups();
      syncStore = const SecureSyncStore();
    } on Object catch (error) {
      debugPrint('Sign-in unavailable: $error');
    }
  }
  // Reminders scheduled on the phone (iPhone and Android). A tap that
  // launched the app arrives before the state exists, so it waits.
  AppState? ready;
  ReminderTap? launchTap;
  ReminderScheduler reminders = const NoReminders();
  if (LocalReminders.available) {
    try {
      reminders = await LocalReminders.start(
        (tap) => ready == null ? launchTap = tap : ready.reminderTapped(tap),
      ).timeout(const Duration(seconds: 5));
    } on Object catch (error) {
      debugPrint('Reminders unavailable: $error');
    }
  }
  // The Quick Settings tile and pinned "Log by voice" icon (Android); a
  // tap that launched the app waits for the state too.
  var voiceAddAtLaunch = false;
  QuickLogShortcuts quickLog = const NoQuickLog();
  if (AndroidQuickLog.available) {
    quickLog = await AndroidQuickLog.start(
      () => ready == null
          ? voiceAddAtLaunch = true
          : ready.voiceAddRequested.value = true,
    );
  }
  final state = AppState(
    repository: repository,
    reminderScheduler: reminders,
    quickLog: quickLog,
    tourAudio: PluginTourAudio(),
    data: data,
    user: user,
    accounts: accounts,
    squadService: squad,
    budgetBackups: backups,
    syncStore: syncStore,
    // Apple Intelligence (iPhone) or Gemini Nano (Android phones that have
    // it) words the coach's answers; on the web, and whenever the model is
    // off or missing, the rule-based coach answers alone.
    coach: OnDeviceCoachModel.supported
        ? const OnDeviceCoach(OnDeviceCoachModel())
        : const LocalCoach(),
    spokenUnderstanding: SpokenUnderstanding.supported
        ? const SpokenUnderstanding(OnDeviceCoachModel())
        : null,
  );
  state.adoptSignedInAccount();
  // A fresh device that's signed in (the web after Google's redirect) asks
  // for the sync passphrase before setup, so it checks before showing
  // anything; otherwise sync catches up in the background.
  //
  // A monthly budget moves on once its month is over, also when the app
  // comes back from the background in a new month. Only after sync has
  // caught up: a phone that was away would otherwise start the month on
  // its old copy, and that change, being the newest, would replace newer
  // edits from other devices. (Offline, the check fails fast and the
  // month starts anyway.)
  Future<void> syncThenNewMonth() async {
    await state.sync.check();
    state.startNewMonthIfDue();
  }

  if (state.account != null && state.needsSetup) {
    await state.sync.check().timeout(
      const Duration(seconds: 6),
      onTimeout: () {},
    );
    state.startNewMonthIfDue();
    unawaited(state.checkForRecap());
  } else {
    // Offers a recap for a month that just ended (or one never shown),
    // once the month has moved on.
    unawaited(syncThenNewMonth().then((_) => state.checkForRecap()));
  }
  // Loaded early so Split a bill can offer your squad from any tab.
  if (Features.socialTab && state.account != null) {
    unawaited(state.refreshSquad());
  }
  // Today's numbers move on at midnight while the app is open.
  state.refreshForToday();
  unawaited(state.checkForWeekRecap());
  ready = state;
  if (launchTap case final tap?) state.reminderTapped(tap);
  if (voiceAddAtLaunch) state.voiceAddRequested.value = true;
  state.refreshReminders();
  // Expenses said to Siri while the app was closed (iPhone only).
  Future<void> takeSiriLogs() async {
    if (state.needsSetup || !VoiceInbox.supported) return;
    state.addSpokenExpenses(await const VoiceInbox().take());
  }

  unawaited(takeSiriLogs());
  // Siri answers budget questions from a copy of the numbers, kept fresh
  // a moment after each change.
  if (VoiceInbox.supported) {
    Timer? pending;
    void shareWithSiri() {
      pending?.cancel();
      pending = Timer(
        const Duration(milliseconds: 600),
        () => unawaited(const VoiceInbox().share(state.siriSummary)),
      );
    }

    state.addListener(shareWithSiri);
    shareWithSiri();
  }
  // With the app lock on, Android keeps balances out of Recents and
  // screenshots.
  if (ScreenPrivacy.available) {
    var secure = state.appLockEnabled;
    unawaited(ScreenPrivacy.setSecure(secure));
    state.addListener(() {
      if (state.appLockEnabled == secure) return;
      secure = state.appLockEnabled;
      unawaited(ScreenPrivacy.setSecure(secure));
    });
  }
  AppLifecycleListener(
    onResume: () {
      state.refreshForToday();
      unawaited(syncThenNewMonth());
      unawaited(state.checkForWeekRecap());
      state.refreshReminders();
      unawaited(takeSiriLogs());
      // A new day changes today's numbers even with nothing logged.
      if (VoiceInbox.supported) {
        unawaited(const VoiceInbox().share(state.siriSummary));
      }
    },
    // Upload a pending change before the app is put away.
    onHide: () => unawaited(state.sync.flush()),
  );

  // Switched off for now. Apple Pay purchases arrive as runway://log links from a Shortcuts
  // automation, both when they launch the app and while it's open.
  // if (!kIsWeb && defaultTargetPlatform == TargetPlatform.iOS) {
  //   AppLinks().uriLinkStream.listen((uri) {
  //     final purchase = ApplePayPurchase.fromUri(uri);
  //     if (purchase != null) state.pendingPurchase.value = purchase;
  //   });
  // }

  // Long-press the app icon → "Log by voice" opens Quick Add listening.
  // On Android the shortcut comes from QuickLog.kt instead, carrying
  // Runway's own secret so other apps can't trigger the mic.
  if (!kIsWeb && defaultTargetPlatform == TargetPlatform.iOS) {
    const actions = QuickActions();
    unawaited(
      actions.initialize((type) {
        if (type == 'voice_add') state.voiceAddRequested.value = true;
      }),
    );
    unawaited(
      actions.setShortcutItems(const [
        ShortcutItem(type: 'voice_add', localizedTitle: 'Log by voice'),
      ]),
    );
  }

  runApp(RunwayApp(state: state));
}

class RunwayApp extends StatefulWidget {
  const RunwayApp({super.key, required this.state, this.intro = true});
  final AppState state;

  /// Play "Mochi's Takeoff" on launch. Tests turn it off.
  final bool intro;

  @override
  State<RunwayApp> createState() => _RunwayAppState();
}

class _RunwayAppState extends State<RunwayApp> {
  final _messenger = GlobalKey<ScaffoldMessengerState>();
  StreamSubscription<SaveProblem>? _problems;

  @override
  void initState() {
    super.initState();
    _listen();
    // Siri logs taken before the first frame had nowhere to show yet.
    WidgetsBinding.instance.addPostFrameCallback((_) => _showSiri());
  }

  @override
  void didUpdateWidget(RunwayApp old) {
    super.didUpdateWidget(old);
    if (old.state != widget.state) _listen();
  }

  @override
  void dispose() {
    _problems?.cancel();
    _siri?.removeListener(_showSiri);
    super.dispose();
  }

  void _listen() {
    _problems?.cancel();
    _problems = widget.state.problems.listen(_showProblem);
    _siri?.removeListener(_showSiri);
    _siri = widget.state.addedFromSiri..addListener(_showSiri);
  }

  ValueNotifier<List<Expense>?>? _siri;

  /// "Added from Siri: $12.00 Chipotle", once per batch.
  void _showSiri() {
    final added = _siri?.value;
    final messenger = _messenger.currentState;
    if (added == null || messenger == null) return;
    _siri!.value = null;
    final what = added.length == 1
        ? '${money(added.single.amount)} ${added.single.title}'
        : '${added.length} expenses';
    _showNote(messenger, 'Added from Siri: $what', const Color(0xFF1E2A3A));
  }

  /// Shown above whatever screen is open, clear of the floating nav bar.
  void _showProblem(SaveProblem problem) {
    final messenger = _messenger.currentState;
    if (messenger == null) return;
    _showNote(messenger, problem.message, const Color(0xFF3A1E24));
  }

  void _showNote(ScaffoldMessengerState messenger, String text, Color color) {
    final bottom = MediaQuery.paddingOf(messenger.context).bottom;
    messenger
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text(text),
          margin: EdgeInsets.fromLTRB(16, 0, 16, bottom + 96),
          duration: const Duration(seconds: 6),
          backgroundColor: color,
        ),
      );
  }

  @override
  Widget build(BuildContext context) {
    final state = widget.state;
    final intro = widget.intro;
    return AppScope(
      state: state,
      child: MaterialApp(
        title: 'runway',
        scaffoldMessengerKey: _messenger,
        // Above the navigator, so the lock and the app-switcher cover hide
        // every screen and sheet.
        builder: (context, child) =>
            PointerTracker(child: LockGate(child: child!)),
        debugShowCheckedModeBanner: false,
        theme: buildTheme(),
        scrollBehavior: const _BouncyScroll(),
        // Decided once at startup; after that, navigation is explicit so the
        // login → home reveal transition can run.
        home: switch ((state.user != null, intro)) {
          (false, _) => WelcomeScreen(playIntro: intro),
          (true, true) => const LaunchIntro(),
          (true, false) => landingFor(state),
        },
      ),
    );
  }
}

/// Bouncing physics everywhere, and mouse-drag scrolling for the macOS preview.
class _BouncyScroll extends MaterialScrollBehavior {
  const _BouncyScroll();

  @override
  ScrollPhysics getScrollPhysics(BuildContext context) =>
      const BouncingScrollPhysics(parent: AlwaysScrollableScrollPhysics());

  @override
  Set<PointerDeviceKind> get dragDevices => {
    ...super.dragDevices,
    PointerDeviceKind.mouse,
    PointerDeviceKind.trackpad,
  };

  @override
  Widget buildOverscrollIndicator(
    BuildContext context,
    Widget child,
    ScrollableDetails details,
  ) => child;
}
