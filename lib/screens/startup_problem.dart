import 'dart:async';

import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import '../app/auth.dart';
import '../app/database.dart';
import '../app/drift_repository.dart';
import '../app/models.dart';
import '../app/theme.dart';
import '../widgets/gradient_button.dart';
import 'settings_screen.dart' show supportUrl;

/// What launch reads from the device before anything is shown.
typedef LocalData = ({
  DriftBudgetRepository repository,
  BudgetData data,
  UserProfile? user,
});

/// Opens the database ([open]), then reads the budget and who's signed in.
///
/// If any of that fails (the Keychain locked before the first unlock, a
/// full disk, a file from a newer Runway), [show] puts up
/// [StartupProblemApp] instead of leaving the launch screen up forever,
/// and this tries again when asked. Nothing is ever deleted here.
Future<LocalData> openLocalData(
  Future<DriftBudgetRepository> Function() open, {
  void Function(Widget app) show = runApp,
  void Function(FlutterErrorDetails details) report = FlutterError.reportError,
}) async {
  for (var attempt = 1; ; attempt++) {
    DriftBudgetRepository? repository;
    try {
      repository = await open();
      final data = await repository.load();
      final user = await repository.currentUser();
      return (repository: repository, data: data, user: user);
    } on Object catch (error, stack) {
      report(
        FlutterErrorDetails(
          exception: error,
          stack: stack,
          library: 'runway storage',
          context: ErrorDescription('while opening your data at launch'),
        ),
      );
      // The next try opens the file afresh.
      try {
        await repository?.close();
      } on Object catch (_) {}
      final retry = Completer<void>();
      show(
        StartupProblemApp(
          // A fresh screen each time, so "Opening…" doesn't stick.
          key: ValueKey(attempt),
          error: error,
          onTryAgain: retry.complete,
        ),
      );
      await retry.future;
    }
  }
}

/// "Runway couldn't open your data", with Try again and a link to help.
class StartupProblemApp extends StatelessWidget {
  const StartupProblemApp({
    super.key,
    required this.error,
    required this.onTryAgain,
  });

  final Object error;
  final VoidCallback onTryAgain;

  @override
  Widget build(BuildContext context) => MaterialApp(
    title: 'runway',
    debugShowCheckedModeBanner: false,
    theme: buildTheme(),
    home: _StartupProblemScreen(error: error, onTryAgain: onTryAgain),
  );
}

class _StartupProblemScreen extends StatefulWidget {
  const _StartupProblemScreen({required this.error, required this.onTryAgain});

  final Object error;
  final VoidCallback onTryAgain;

  @override
  State<_StartupProblemScreen> createState() => _StartupProblemScreenState();
}

class _StartupProblemScreenState extends State<_StartupProblemScreen> {
  bool _trying = false;

  String get _why => widget.error is DatabaseTooNewException
      ? 'It was saved by a newer version of Runway. Update Runway from the '
            'App Store, then open it again.'
      : 'Your budget is still on this phone; nothing was deleted. This can '
            'happen just after a restart, before the phone is unlocked, or '
            'when storage is full. Try again, or restart your phone.';

  Future<void> _help() async {
    final messenger = ScaffoldMessenger.of(context);
    var opened = false;
    try {
      opened = await launchUrl(
        Uri.parse(supportUrl),
        mode: LaunchMode.inAppBrowserView,
      );
    } on Exception {
      opened = false;
    }
    if (!opened) {
      messenger.showSnackBar(
        const SnackBar(content: Text('Help is at $supportUrl')),
      );
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    backgroundColor: AppColors.bg,
    body: SafeArea(
      child: Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(24),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 420),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const Text(
                  'Runway couldn\'t open your data',
                  style: AppText.title,
                  textAlign: TextAlign.center,
                ),
                const SizedBox(height: 12),
                Text(_why, style: AppText.label, textAlign: TextAlign.center),
                const SizedBox(height: 28),
                GradientButton(
                  label: _trying ? 'Opening…' : 'Try again',
                  onTap: _trying
                      ? null
                      : () {
                          setState(() => _trying = true);
                          widget.onTryAgain();
                        },
                ),
                const SizedBox(height: 8),
                TextButton(
                  onPressed: _help,
                  child: const Text(
                    'Get help',
                    style: TextStyle(color: AppColors.muted),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    ),
  );
}
