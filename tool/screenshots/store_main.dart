// The real app with a sample semester, stepping through the App Store
// screenshots by itself. Run by tool/store_screenshots.sh, which takes a
// screenshot each time this prints "SHOT:<name>".
import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:runway/app/app_state.dart';
import 'package:runway/app/auth.dart';
import 'package:runway/app/models.dart';
import 'package:runway/app/repository.dart';
import 'package:runway/main.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  // 9:41 in the morning, to match the status bar.
  final today = DateTime.now();
  final now = DateTime(today.year, today.month, today.day, 9, 41);
  final state = AppState(
    repository: MockBudgetRepository(now: now),
    data: MockBudgetRepository.seed(now),
    user: const UserProfile(name: 'Alex', email: 'alex@uni.edu'),
    clock: () => now,
  );
  // A believable semester that lasts to the end: a bit more to start with,
  // a campus job, a savings goal, and something being saved for. (Money
  // put into a jar counts as today's spending, so the jar starts empty.)
  final term = state.term;
  state
    ..updateTerm(
      Term(
        name: term.name,
        start: term.start,
        end: term.end,
        startingBalance: term.startingBalance + 1100,
        period: term.period,
      ),
    )
    ..addIncome(
      name: 'Campus job',
      amount: 180,
      frequency: IncomeFrequency.biweekly,
      firstDate: now.add(const Duration(days: 3)),
    )
    ..setSavingsGoal(300)
    ..startJar(name: 'AirPods', target: 129);
  runApp(RunwayApp(state: state, intro: false));
  await _wait(4000);

  await _shot('01-home');

  await _tap('Add expense', semantics: true, ms: 1800);
  for (final key in ['1', '2', '.', '5', '0']) {
    await _tap(key, ms: 200);
  }
  await _shot('02-quick-add');
  _rootNavigator()?.maybePop();
  await _wait(1200);

  await _tap('Coach');
  await _tap('Boba \$6');
  await _wait(2000);
  await _tap('Concert ticket \$60');
  await _wait(2500);
  await _shot('03-coach');

  await _tap('Savings');
  await _shot('04-savings');

  await _tap('Friends');
  await _shot('05-friends');
  await _tap('Split a bill', ms: 1800);
  // The sheet's description and total are the last two fields on screen
  // (other tabs keep theirs, like Coach's question box).
  final fields = _textControllers();
  if (fields.length >= 2) {
    fields[fields.length - 2].text = 'Costco run';
    fields[fields.length - 1].text = '84.60';
  }
  await _wait(400);
  await _tap('\u{1F98A} Maya', ms: 400);
  await _tap('\u{1F43C} Aarav', ms: 600);
  FocusManager.instance.primaryFocus?.unfocus();
  await _shot('05b-split');
  _rootNavigator()?.maybePop();
  await _wait(1200);

  await _tap('Home');
  await _swipeUp(560);
  await _shot('06-runway');
  await _swipeUp(700);
  await _tap('Calendar', ms: 1800);
  // Last month is full of days; this one has only just begun.
  await _tap('Previous month', semantics: true, ms: 1200);
  await _shot('07-calendar');

  // ignore: avoid_print
  print('SHOTS_DONE');
}

Future<void> _wait(int ms) => Future.delayed(Duration(milliseconds: ms));

/// Lets the screen settle, then asks for a screenshot and holds still.
Future<void> _shot(String name) async {
  await _wait(1200);
  // ignore: avoid_print
  print('SHOT:$name');
  await _wait(3000);
}

/// The last on-screen widget showing [text] (the topmost, since sheets
/// and pushed screens come later in the tree), or with that semantics
/// label.
Element? _find(String text, {bool semantics = false}) {
  Element? found;
  void visit(Element e) {
    final w = e.widget;
    final matches = semantics
        ? (w is Semantics && w.properties.label == text)
        : (w is Text && w.data == text);
    if (matches) {
      final box = e.renderObject;
      if (box is RenderBox && box.attached && box.hasSize) found = e;
    }
    e.visitChildren(visit);
  }

  WidgetsBinding.instance.rootElement?.visitChildren(visit);
  return found;
}

var _pointer = 1;

/// Taps the middle of what [_find] finds, like a finger would.
Future<void> _tap(String text, {bool semantics = false, int ms = 1000}) async {
  final element = _find(text, semantics: semantics);
  if (element == null) {
    // ignore: avoid_print
    print('SHOT_MISSING:$text');
    return;
  }
  final box = element.renderObject! as RenderBox;
  final at = box.localToGlobal(box.size.center(Offset.zero));
  final id = _pointer++;
  GestureBinding.instance.handlePointerEvent(
    PointerDownEvent(pointer: id, position: at),
  );
  await _wait(60);
  GestureBinding.instance.handlePointerEvent(
    PointerUpEvent(pointer: id, position: at),
  );
  await _wait(ms);
}

/// Drags the page up by [dy] points, like scrolling with a finger.
Future<void> _swipeUp(double dy) async {
  final size =
      WidgetsBinding.instance.platformDispatcher.views.first.physicalSize /
      WidgetsBinding.instance.platformDispatcher.views.first.devicePixelRatio;
  final start = Offset(size.width / 2, size.height * 0.7);
  final id = _pointer++;
  const steps = 20;
  GestureBinding.instance.handlePointerEvent(
    PointerDownEvent(pointer: id, position: start),
  );
  for (var i = 1; i <= steps; i++) {
    await _wait(16);
    GestureBinding.instance.handlePointerEvent(
      PointerMoveEvent(
        pointer: id,
        position: start - Offset(0, dy * i / steps),
        delta: Offset(0, -dy / steps),
      ),
    );
  }
  // Hold still a moment so it doesn't fling.
  await _wait(120);
  GestureBinding.instance.handlePointerEvent(
    PointerUpEvent(pointer: id, position: start - Offset(0, dy)),
  );
  await _wait(1200);
}

/// The text fields on screen, in order, by their controllers.
List<TextEditingController> _textControllers() {
  final found = <TextEditingController>[];
  void visit(Element e) {
    final w = e.widget;
    if (w is EditableText) found.add(w.controller);
    e.visitChildren(visit);
  }

  WidgetsBinding.instance.rootElement?.visitChildren(visit);
  return found;
}

NavigatorState? _rootNavigator() {
  NavigatorState? found;
  void visit(Element e) {
    if (e is StatefulElement && e.state is NavigatorState) {
      found ??= e.state as NavigatorState;
      return;
    }
    e.visitChildren(visit);
  }

  WidgetsBinding.instance.rootElement?.visitChildren(visit);
  return found;
}
