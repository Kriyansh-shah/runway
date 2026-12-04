/// Reminders scheduled on the phone itself: no server. A notification's
/// words are fixed when it's scheduled, so the plan is redone every time
/// the app opens or something changes ([planReminders]); that's also how
/// the evening check-in disappears once something is logged that day.
library;

import 'format.dart';
import 'models.dart';

/// What tapping a reminder opens.
enum ReminderTap { home, quickAdd }

class PlannedReminder {
  const PlannedReminder({
    required this.id,
    required this.at,
    required this.title,
    required this.body,
    required this.tap,
  });

  final int id;
  final DateTime at;
  final String title;
  final String body;
  final ReminderTap tap;

  @override
  String toString() => '$at $title: $body';
}

/// Shows [PlannedReminder]s on the phone. [NoReminders] where there's no
/// such thing (web, the macOS preview, tests).
abstract interface class ReminderScheduler {
  bool get supported;

  /// Asks to show notifications; true if allowed.
  Future<bool> requestPermission();

  /// Cancels everything scheduled before and schedules [reminders].
  Future<void> replaceAll(List<PlannedReminder> reminders);
}

class NoReminders implements ReminderScheduler {
  const NoReminders();

  @override
  bool get supported => false;

  @override
  Future<bool> requestPermission() async => false;

  @override
  Future<void> replaceAll(List<PlannedReminder> reminders) async {}
}

/// The next [days] days of reminders, at most one a day: a bill due the
/// next day comes first, then Sunday's recap, then the evening check-in.
/// A bill whose day-before reminder time has already gone (added at noon,
/// due tomorrow) is reminded on the morning it's due instead.
/// Nothing past the end of [term]. With [hideAmounts] (the app lock is on)
/// bills don't show names or amounts on the lock screen.
List<PlannedReminder> planReminders({
  required ReminderSettings settings,
  required DateTime now,
  required Term term,
  required List<UpcomingCost> upcoming,
  required List<Expense> expenses,
  bool hideAmounts = false,
  int days = 14,
}) {
  if (!settings.any) return const [];
  final today = dateOnly(now);
  final last = dateOnly(term.end);
  final loggedToday = expenses.any((e) => sameDay(e.date, today));
  final planned = <PlannedReminder>[];
  for (var i = 0; i < days; i++) {
    final day = DateTime(today.year, today.month, today.day + i);
    if (day.isAfter(last)) break;
    DateTime at(int hour) => DateTime(day.year, day.month, day.day, hour);
    final tomorrow = DateTime(day.year, day.month, day.day + 1);
    // Bills due on [day] whose 9am-the-day-before has already gone.
    final dayBeforeAhead = DateTime(
      day.year,
      day.month,
      day.day - 1,
      9,
    ).isAfter(now);
    final dueToday = settings.bills && !dayBeforeAhead
        ? [
            for (final c in upcoming)
              if (sameDay(c.dueDate, day)) c,
          ]
        : const <UpcomingCost>[];
    final due = settings.bills
        ? [
            for (final c in upcoming)
              if (sameDay(c.dueDate, tomorrow)) c,
          ]
        : const <UpcomingCost>[];

    final PlannedReminder? reminder;
    if ((due.isNotEmpty || dueToday.isNotEmpty) && at(9).isAfter(now)) {
      reminder = _billReminder(
        i,
        at(9),
        due,
        today: dueToday,
        hideAmounts: hideAmounts,
      );
    } else if (settings.weeklyRecap &&
        day.weekday == DateTime.sunday &&
        at(9).isAfter(now) &&
        _recapReady(day, term)) {
      reminder = PlannedReminder(
        id: i * 10 + 2,
        at: at(9),
        title: 'Your week\'s recap is ready',
        body: 'See how last week went.',
        tap: ReminderTap.home,
      );
    } else if (settings.checkIn &&
        at(20).isAfter(now) &&
        !(i == 0 && loggedToday)) {
      reminder = PlannedReminder(
        id: i * 10 + 3,
        at: at(20),
        title: 'Anything to log today?',
        body: 'Nothing logged yet today. Tap to add it.',
        tap: ReminderTap.quickAdd,
      );
    } else {
      reminder = null;
    }
    if (reminder != null) planned.add(reminder);
  }
  return planned;
}

/// One reminder for the bills due tomorrow and any due [today] that
/// missed their day-before reminder.
PlannedReminder _billReminder(
  int day,
  DateTime at,
  List<UpcomingCost> due, {
  List<UpcomingCost> today = const [],
  required bool hideAmounts,
}) {
  final body = [
    if (today.isNotEmpty) _billsDue(today, 'today', hideAmounts: hideAmounts),
    if (due.isNotEmpty) _billsDue(due, 'tomorrow', hideAmounts: hideAmounts),
  ].join(' ');
  return PlannedReminder(
    id: day * 10 + 1,
    at: at,
    title: hideAmounts
        ? 'Bill reminder'
        : today.isNotEmpty
        ? 'Due today'
        : 'Due tomorrow',
    body: body,
    tap: ReminderTap.home,
  );
}

/// "Rent (\$850) is due tomorrow. It's already set aside."
String _billsDue(
  List<UpcomingCost> due,
  String when, {
  required bool hideAmounts,
}) {
  if (hideAmounts) {
    return due.length == 1
        ? 'A bill is due $when. Open Runway to see it.'
        : '${due.length} bills are due $when. Open Runway to see them.';
  }
  if (due.length == 1) {
    final c = due.single;
    return '${c.name} (${money(c.amount)}) is due $when. It\'s already set '
        'aside.';
  }
  final names = [for (final c in due) c.name];
  final total = due.fold<double>(0, (s, c) => s + c.amount);
  return '${names.take(names.length - 1).join(', ')} and ${names.last} '
      '(${money(total)} in all) are due $when. They\'re already set aside.';
}

/// Whether Home has a recap for the week ending the day before [sunday]:
/// at least 3 of its days inside [term] (see lastWeekRecap).
bool _recapReady(DateTime sunday, Term term) {
  final weekStart = DateTime(sunday.year, sunday.month, sunday.day - 7);
  final weekEnd = DateTime(sunday.year, sunday.month, sunday.day - 1);
  final from = dateOnly(term.start).isAfter(weekStart)
      ? dateOnly(term.start)
      : weekStart;
  final to = dateOnly(term.end).isBefore(weekEnd)
      ? dateOnly(term.end)
      : weekEnd;
  return daysBetween(from, to) + 1 >= 3;
}
