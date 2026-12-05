// Every main screen on a small phone with large text, at the extremes: the
// biggest amounts the inputs allow, and a budget spent far past zero. A
// layout overflow fails the test, so these catch "$999,999" not fitting.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:runway/app/app_state.dart';
import 'package:runway/app/auth.dart';
import 'package:runway/app/features.dart';
import 'package:runway/app/models.dart';
import 'package:runway/app/repository.dart';
import 'package:runway/main.dart';
import 'package:runway/widgets/content_width.dart';

final _now = DateTime(2026, 10, 2, 15);

Future<void> _settle(WidgetTester tester, [int ms = 1500]) async {
  for (var t = 0; t < ms; t += 16) {
    await tester.pump(const Duration(milliseconds: 16));
  }
}

AppState _state({
  required double balance,
  double goal = 0,
  List<Expense> expenses = const [],
  List<UpcomingCost> upcoming = const [],
}) {
  final demo = MockBudgetRepository.seed(_now);
  return AppState(
    repository: MockBudgetRepository(now: _now),
    data: BudgetData(
      term: Term(
        name: 'A very long semester name here',
        start: DateTime(2026, 9, 1),
        end: DateTime(2026, 12, 11),
        startingBalance: balance,
        savingsGoal: goal,
      ),
      expenses: expenses,
      upcoming: upcoming,
      friends: demo.friends,
      splits: demo.splits,
      challengeStart: demo.challengeStart,
      savingsAsked: true,
    ),
    user: const UserProfile(name: 'Maximiliana', email: 'max@uni.edu'),
    clock: () => _now,
  );
}

Expense _spent(double amount, DateTime date, {String? note}) => Expense(
  id: 'e$amount${date.day}',
  amount: amount,
  category: ExpenseCategory.shopping,
  isNeed: false,
  date: date,
  note: note,
);

/// Opens each tab on an iPhone SE-sized screen with 1.3× text.
Future<void> _visitEveryTab(WidgetTester tester, AppState state) async {
  tester.view.physicalSize = const Size(750, 1334);
  tester.view.devicePixelRatio = 2;
  tester.platformDispatcher.textScaleFactorTestValue = 1.3;
  addTearDown(tester.view.reset);
  addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);

  await tester.pumpWidget(RunwayApp(state: state, intro: false));
  await _settle(tester);
  expect(find.text('Safe to spend today'), findsOneWidget);
  // Down the whole of Home, past the stats, Coming up and Recent.
  await tester.drag(find.byType(Scrollable).first, const Offset(0, -3000));
  await _settle(tester, 600);

  for (final tab in ['Savings', 'Coach', 'Squad', 'Home']) {
    await tester.tap(find.text(tab).last);
    await _settle(tester);
  }
}

void main() {
  testWidgets('the biggest amounts fit on every screen', (tester) async {
    final state = _state(
      balance: 999999.99,
      goal: 500000,
      expenses: [
        _spent(999999.99 / 4, DateTime(2026, 9, 2), note: 'x' * 40),
        _spent(0.01, _now),
      ],
      upcoming: [
        UpcomingCost(
          id: 'big',
          emoji: '🏠',
          name: 'A cost with the longest name allowed',
          amount: 249999.99,
          dueDate: DateTime(2026, 11, 1),
        ),
      ],
    );
    await _visitEveryTab(tester, state);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a budget spent far past zero still lays out', (tester) async {
    final state = _state(balance: 10, expenses: [_spent(999999.99, _now)]);
    expect(state.snapshot.available, lessThan(-999000));
    await _visitEveryTab(tester, state);
    expect(tester.takeException(), isNull);
  });

  testWidgets('nothing at all: \$0 and no spending', (tester) async {
    await _visitEveryTab(tester, _state(balance: 0));
    expect(tester.takeException(), isNull);
  });

  group('wide screens', () {
    /// Every tab at [size] (logical pixels), with [insets] like a notched
    /// phone on its side.
    Future<void> visit(
      WidgetTester tester,
      Size size, {
      EdgeInsets insets = EdgeInsets.zero,
    }) async {
      tester.view.physicalSize = size * 2;
      tester.view.devicePixelRatio = 2;
      tester.view.padding = FakeViewPadding(
        left: insets.left * 2,
        right: insets.right * 2,
        bottom: insets.bottom * 2,
      );
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        RunwayApp(state: _state(balance: 2000), intro: false),
      );
      await _settle(tester);
      expect(find.text('Safe to spend today'), findsOneWidget);
      final ring = tester.getCenter(find.text('Safe to spend today'));
      expect(ring.dx, closeTo(size.width / 2, 1));
      final tabs = [
        'Savings',
        'Coach',
        if (Features.socialTab) Features.squad ? 'Squad' : 'Friends',
        'Home',
      ];
      for (final tab in tabs) {
        await tester.tap(find.text(tab).last);
        await _settle(tester);
      }
      expect(tester.takeException(), isNull);
    }

    testWidgets('iPad landscape: centered, nothing overflows', (tester) async {
      await visit(tester, const Size(1366, 1024));
      final home = tester.getRect(find.text('Runway').first);
      expect(home.left, greaterThan((1366 - maxContentWidth) / 2 - 1));
    });

    testWidgets('a notched phone on its side keeps the nav bar clear', (
      tester,
    ) async {
      await visit(
        tester,
        const Size(844, 390),
        insets: const EdgeInsets.only(left: 47, right: 47, bottom: 21),
      );
      final nav = tester.getRect(find.text('Home').last);
      expect(nav.left, greaterThan(47));
    });

    testWidgets('phones are unchanged', (tester) async {
      tester.view.physicalSize = const Size(780, 1688);
      tester.view.devicePixelRatio = 2;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        RunwayApp(state: _state(balance: 2000), intro: false),
      );
      await _settle(tester);
      final card = tester.getRect(find.text('Runway').first);
      expect(card.left, lessThan(60));
    });
  });

  testWidgets('after the semester ends, Home offers the next one', (
    tester,
  ) async {
    final ended = DateTime(2027, 1, 10, 12);
    final demo = MockBudgetRepository.seed(ended);
    final state = AppState(
      repository: MockBudgetRepository(now: ended),
      data: BudgetData(
        term: Term(
          name: 'Fall',
          start: DateTime(2026, 9, 1),
          end: DateTime(2026, 12, 11),
          startingBalance: 2000,
        ),
        expenses: const [],
        upcoming: const [],
        friends: demo.friends,
        splits: demo.splits,
        challengeStart: demo.challengeStart,
        savingsAsked: true,
      ),
      user: const UserProfile(name: 'Alex', email: 'alex@uni.edu'),
      clock: () => ended,
    );
    await tester.pumpWidget(RunwayApp(state: state, intro: false));
    await _settle(tester);
    expect(find.text('Safe to spend today'), findsNothing);
    expect(find.text('Your semester ended'), findsOneWidget);
    await tester.tap(find.text('Start your next semester'));
    await _settle(tester);
    expect(find.text('Start a new semester?'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
