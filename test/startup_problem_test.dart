import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:runway/app/auth.dart';
import 'package:runway/app/database.dart';
import 'package:runway/app/drift_repository.dart';
import 'package:runway/app/models.dart';
import 'package:runway/app/repository.dart';
import 'package:runway/screens/startup_problem.dart';

/// A database that can't be read until [failures] runs out.
class _Unreadable extends DriftBudgetRepository {
  _Unreadable(this.failures, {this.error = 'disk I/O error'})
    : super(RunwayDatabase(NativeDatabase.memory()));

  int failures;
  final Object error;
  bool closed = false;

  @override
  Future<BudgetData> load() async {
    if (failures > 0) {
      failures--;
      Error.throwWithStackTrace(error, StackTrace.current);
    }
    return MockBudgetRepository.seed(DateTime(2026, 10, 2));
  }

  @override
  Future<UserProfile?> currentUser() async => const UserProfile(name: 'Ana');

  @override
  Future<void> close() async => closed = true;
}

/// Errors at launch are reported (for crash logs) as well as shown; the
/// tests only look at what's shown.
void _quiet(FlutterErrorDetails _) {}

void main() {
  setUpAll(() => driftRuntimeOptions.dontWarnAboutMultipleDatabases = true);

  testWidgets('a launch that can\'t read the data says so, then retries', (
    tester,
  ) async {
    final opened = <_Unreadable>[];
    final repo = _Unreadable(2);
    Widget? shown;
    var done = false;
    final result =
        openLocalData(
          () async {
            opened.add(repo);
            return repo;
          },
          show: (app) => shown = app,
          report: _quiet,
        ).then((d) {
          done = true;
          return d;
        });

    await tester.pump();
    expect(done, isFalse);
    await tester.pumpWidget(shown!);
    expect(find.text('Runway couldn\'t open your data'), findsOneWidget);
    expect(find.textContaining('nothing was deleted'), findsOneWidget);
    expect(find.text('Get help'), findsOneWidget);
    expect(repo.closed, isTrue);

    // Still failing: the screen comes back, ready to try again.
    await tester.tap(find.text('Try again'));
    await tester.pump();
    expect(find.text('Opening…'), findsOneWidget);
    await tester.pumpWidget(shown!);
    expect(find.text('Try again'), findsOneWidget);
    expect(done, isFalse);

    await tester.tap(find.text('Try again'));
    await tester.pump();
    expect(done, isTrue);
    final data = await result;
    expect(data.user?.name, 'Ana');
    expect(data.data.term.name, 'Fall term');
    expect(opened, hasLength(3));
  });

  testWidgets('data from a newer Runway asks for an update', (tester) async {
    Widget? shown;
    final repo = _Unreadable(1, error: const DatabaseTooNewException(9, 8));
    final result = openLocalData(
      () async => repo,
      show: (app) => shown = app,
      report: _quiet,
    );
    await tester.pump();
    await tester.pumpWidget(shown!);
    expect(find.textContaining('newer version of Runway'), findsOneWidget);
    await tester.tap(find.text('Try again'));
    await tester.pump();
    expect((await result).user?.name, 'Ana');
  });

  testWidgets('a database that can\'t even be opened gets the same screen', (
    tester,
  ) async {
    Widget? shown;
    var tries = 0;
    final result = openLocalData(
      () async {
        if (tries++ == 0) throw StateError('Keychain locked');
        return _Unreadable(0);
      },
      show: (app) => shown = app,
      report: _quiet,
    );
    await tester.pump();
    await tester.pumpWidget(shown!);
    expect(find.text('Runway couldn\'t open your data'), findsOneWidget);
    await tester.tap(find.text('Try again'));
    await tester.pump();
    expect((await result).user?.name, 'Ana');
  });
}
