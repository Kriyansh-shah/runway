import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:runway/app/app_state.dart';
import 'package:runway/app/auth.dart';
import 'package:runway/app/budget_math.dart';
import 'package:runway/app/database.dart';
import 'package:runway/app/drift_repository.dart';
import 'package:runway/app/models.dart';
import 'package:runway/app/repository.dart';
import 'package:sqlite3/sqlite3.dart' show Database, sqlite3;

/// Every test uses a real SQLite file, and "reopening" means closing the
/// database and opening the same file again — exactly like quitting and
/// relaunching the app.
void main() {
  final now = DateTime(2026, 10, 2, 15);
  late Directory dir;
  late File file;
  final open = <DriftBudgetRepository>[];

  DriftBudgetRepository openRepo({DateTime? at}) {
    final repo = DriftBudgetRepository(
      RunwayDatabase(NativeDatabase(file)),
      clock: () => at ?? now,
    );
    open.add(repo);
    return repo;
  }

  /// Closes [repo] and opens the same file again ("relaunch the app").
  Future<DriftBudgetRepository> reopen(DriftBudgetRepository repo) async {
    await repo.close();
    open.remove(repo);
    return openRepo();
  }

  Expense expense(String id, double amount, {String? note}) => Expense(
    id: id,
    amount: amount,
    category: ExpenseCategory.rideshare,
    isNeed: true,
    date: now.add(const Duration(minutes: 5)),
    note: note,
  );

  /// Turns schema 6's savings columns back into schema 5.
  Future<void> dropSavingsColumns(RunwayDatabase db) async {
    await db.customStatement(
      'ALTER TABLE terms DROP COLUMN savings_goal_cents',
    );
    await db.customStatement('ALTER TABLE terms DROP COLUMN saved_cents');
  }

  setUpAll(() => driftRuntimeOptions.dontWarnAboutMultipleDatabases = true);

  setUp(() {
    dir = Directory.systemTemp.createTempSync('runway_db_test');
    file = File('${dir.path}/runway.sqlite');
  });

  tearDown(() async {
    for (final r in open) {
      await r.close();
    }
    open.clear();
    dir.deleteSync(recursive: true);
  });

  test('first launch seeds the demo data exactly once', () async {
    var repo = openRepo();
    final first = await repo.load();
    final mock = MockBudgetRepository.seed(now);
    expect(first.expenses.length, mock.expenses.length);
    expect(first.upcoming.length, 3);
    expect(first.friends.map((f) => f.name), ['Maya', 'Aarav', 'Jules']);
    expect(first.splits.map((s) => s.person), ['Aarav', 'Maya']);

    // Same numbers as the in-memory demo: 14 days short.
    final s = computeRunway(
      term: first.term,
      expenses: first.expenses,
      upcoming: first.upcoming,
      today: now,
    );
    expect(s.daysShort, 14);
    expect(s.totalSpent, closeTo(MockBudgetRepository.seededTotal + 4.5, 1e-9));

    repo = await reopen(repo);
    final second = await repo.load();
    expect(second.expenses.length, first.expenses.length); // not re-seeded
  });

  test('expenses survive closing and reopening', () async {
    var repo = openRepo();
    await repo.load();
    await repo.addExpense(expense('e1', 27.35, note: 'Uber to airport'));

    repo = await reopen(repo);
    final data = await repo.load();
    final e = data.expenses.singleWhere((e) => e.id == 'e1');
    expect(e.amount, 27.35);
    expect(e.note, 'Uber to airport');
    expect(e.category, ExpenseCategory.rideshare);
    expect(e.isNeed, isTrue);
    expect(e.date, now.add(const Duration(minutes: 5)));
  });

  test('money is stored as exact cents', () async {
    var repo = openRepo();
    await repo.load();
    // 0.1 + 0.2 style values must not drift.
    for (final (i, amount) in [0.1, 0.2, 12.40, 4.5, 1299.99].indexed) {
      await repo.addExpense(expense('c$i', amount));
    }
    repo = await reopen(repo);
    final amounts = (await repo.load()).expenses
        .where((e) => e.id.startsWith('c'))
        .map((e) => e.amount);
    expect(amounts, [0.1, 0.2, 12.40, 4.5, 1299.99]);
  });

  test('calendar dates come back as local midnight', () async {
    var repo = openRepo();
    final before = await repo.load();
    repo = await reopen(repo);
    final after = await repo.load();
    expect(after.term.start, before.term.start);
    expect(after.term.end, DateTime(2026, 12, 11));
    expect(after.upcoming.first.dueDate, DateTime(2026, 10, 11));
    expect(after.challengeStart, DateTime(2026, 9, 29));
  });

  test('a split bill saves IOUs and your share together, in order', () async {
    var repo = openRepo();
    await repo.load();
    final splits = [
      for (final p in ['Maya', 'Jules'])
        BillSplit(
          id: 's-$p',
          person: p,
          amount: 12,
          note: 'Takeout',
          theyOweYou: true,
        ),
    ];
    await repo.splitBill(splits, expense('mine', 12, note: 'Takeout'));

    repo = await reopen(repo);
    final data = await repo.load();
    expect(data.splits.map((s) => s.person), [
      'Maya',
      'Jules',
      'Aarav',
      'Maya',
    ]);
    expect(data.expenses.where((e) => e.id == 'mine'), hasLength(1));
  });

  test('a failed split bill saves nothing', () async {
    var repo = openRepo();
    final before = await repo.load();
    final clash = BillSplit(
      id: 'dup',
      person: 'Maya',
      amount: 5,
      note: 'x',
      theyOweYou: true,
    );
    // The duplicate id makes the second insert fail mid-transaction.
    await expectLater(
      repo.splitBill([clash, clash], expense('never', 5)),
      throwsA(anything),
    );

    repo = await reopen(repo);
    final after = await repo.load();
    expect(after.splits.length, before.splits.length);
    expect(after.expenses.any((e) => e.id == 'never'), isFalse);
  });

  test('settled splits stay hidden after reopening', () async {
    var repo = openRepo();
    await repo.load();
    await repo.settleSplit('pizza');
    repo = await reopen(repo);
    expect((await repo.load()).splits.map((s) => s.id), ['wifi']);
  });

  test('the signed-in user is remembered until sign out', () async {
    var repo = openRepo();
    await repo.load();
    expect(await repo.currentUser(), isNull);

    await repo.setCurrentUser(
      const UserProfile(name: 'Maya', email: 'maya@uni.edu'),
    );
    repo = await reopen(repo);
    final user = await repo.currentUser();
    expect(user?.name, 'Maya');
    expect(user?.email, 'maya@uni.edu');

    await repo.setCurrentUser(null);
    repo = await reopen(repo);
    expect(await repo.currentUser(), isNull);
  });

  test('term changes and new upcoming costs are saved', () async {
    var repo = openRepo();
    final data = await repo.load();
    await repo.saveTerm(
      Term(
        name: 'Spring term',
        start: data.term.start,
        end: DateTime(2027, 5, 1),
        startingBalance: 4100.50,
      ),
    );
    await repo.addUpcomingCost(
      UpcomingCost(
        id: 'concert',
        emoji: '🎤',
        name: 'Concert',
        amount: 60,
        dueDate: DateTime(2026, 11, 2),
      ),
    );

    repo = await reopen(repo);
    final after = await repo.load();
    expect(after.term.name, 'Spring term');
    expect(after.term.end, DateTime(2027, 5, 1));
    expect(after.term.startingBalance, 4100.50);
    expect(after.upcoming.map((c) => c.name), contains('Concert'));
  });

  test('AppState changes reach the database', () async {
    var repo = openRepo();
    final state = AppState(
      repository: repo,
      data: await repo.load(),
      clock: () => now,
    );
    state.addExpense(
      amount: 9.99,
      category: ExpenseCategory.fun,
      isNeed: false,
      note: 'Movie',
    );
    state.splitBill(
      description: 'Groceries',
      total: 30,
      roommates: state.friends.take(2).toList(),
      category: ExpenseCategory.groceries,
      isNeed: true,
    );
    state.settleSplit('wifi');
    state.signedIn(const UserProfile(name: 'Alex', email: 'alex@uni.edu'));
    await pumpEventQueue(times: 100); // let the background saves finish

    repo = await reopen(repo);
    final data = await repo.load();
    final relaunched = AppState(
      repository: repo,
      data: data,
      user: await repo.currentUser(),
      clock: () => now,
    );
    expect(relaunched.user?.name, 'Alex');
    expect(
      relaunched.recentExpenses(10).map((e) => e.title),
      containsAll(['Movie', 'Groceries']),
    );
    expect(relaunched.splits.map((s) => s.note), [
      'Groceries',
      'Groceries',
      'Pizza night',
    ]);
    expect(
      relaunched.snapshot.totalSpent,
      closeTo(state.snapshot.totalSpent, 1e-9),
    );
  });

  test('setup replaces the demo term and survives reopening', () async {
    var repo = openRepo();
    final demo = await repo.load();
    expect(demo.needsSetup, isTrue);

    final state = AppState(repository: repo, data: demo, clock: () => now);
    final term = Term(
      name: 'Spring term',
      start: DateTime(2026, 10, 1),
      end: DateTime(2026, 12, 20),
      startingBalance: 2500,
    );
    state.startTerm(term, [
      UpcomingCost(
        id: 'u1',
        emoji: '📌',
        name: 'Flight home',
        amount: 300,
        dueDate: DateTime(2026, 12, 18),
      ),
    ]);
    expect(state.needsSetup, isFalse);
    expect(state.recentExpenses(), isEmpty);
    expect(state.snapshot.available, 2200);
    // Logged right after setup, so it must land in the new term.
    state.addExpense(
      amount: 12,
      category: ExpenseCategory.coffee,
      isNeed: false,
    );
    await pumpEventQueue(times: 100);

    repo = await reopen(repo);
    final data = await repo.load();
    expect(data.needsSetup, isFalse);
    expect(data.term.name, 'Spring term');
    expect(data.term.start, DateTime(2026, 10, 1));
    expect(data.term.end, DateTime(2026, 12, 20));
    expect(data.term.startingBalance, 2500);
    expect(data.expenses.map((e) => e.amount), [12]);
    expect(data.upcoming.map((c) => c.name), ['Flight home']);
    // The demo's sample people are gone: nobody real is called Aarav.
    expect(demo.friends, isNotEmpty);
    expect(data.friends, isEmpty);
    expect(data.splits, isEmpty);
  });

  test('money coming in survives reopening, stopping and deleting', () async {
    var repo = openRepo();
    await repo.load();
    await repo.addIncome(
      Income(
        id: 'job',
        name: 'Campus job',
        amount: 312.40,
        frequency: IncomeFrequency.biweekly,
        firstDate: DateTime(2026, 10, 9),
      ),
    );
    await repo.addIncome(
      Income(
        id: 'gift',
        name: 'Birthday',
        amount: 50,
        frequency: IncomeFrequency.once,
        firstDate: DateTime(2026, 10, 1),
      ),
    );
    await repo.stopIncome('job', DateTime(2026, 11, 20));
    await repo.deleteIncome('gift');

    repo = await reopen(repo);
    final job = (await repo.load()).incomes.single;
    expect(job.name, 'Campus job');
    expect(job.amount, 312.40);
    expect(job.frequency, IncomeFrequency.biweekly);
    expect(job.firstDate, DateTime(2026, 10, 9));
    expect(job.endsOn, DateTime(2026, 11, 20));
  });

  test('paying a cost logs a planned expense and removes it', () async {
    var repo = openRepo();
    final before = await repo.load();
    final phone = before.upcoming.first;
    await repo.payUpcomingCost(
      phone.id,
      Expense(
        id: 'paid-phone',
        amount: phone.amount,
        category: ExpenseCategory.bills,
        isNeed: true,
        date: now,
        note: phone.name,
        planned: true,
      ),
    );
    await repo.deleteUpcomingCost(before.upcoming.last.id);

    repo = await reopen(repo);
    final after = await repo.load();
    expect(after.upcoming.map((c) => c.id), [before.upcoming[1].id]);
    final paid = after.expenses.singleWhere((e) => e.id == 'paid-phone');
    expect(paid.planned, isTrue);
    expect(paid.amount, phone.amount);
    expect(after.expenses.where((e) => e.planned), hasLength(1));
  });

  test('a failed payment leaves the cost unpaid', () async {
    final repo = openRepo();
    final before = await repo.load();
    // Reusing an existing expense id makes the insert fail mid-transaction.
    final clash = before.expenses.first;
    await expectLater(
      repo.payUpcomingCost(
        before.upcoming.first.id,
        Expense(
          id: clash.id,
          amount: 1,
          category: ExpenseCategory.bills,
          isNeed: true,
          date: now,
          planned: true,
        ),
      ),
      throwsA(anything),
    );
    expect((await repo.load()).upcoming.length, before.upcoming.length);
  });

  test('erasing everything starts over like a fresh install', () async {
    var repo = openRepo();
    final state = AppState(
      repository: repo,
      data: await repo.load(),
      user: const UserProfile(name: 'Alex', email: 'alex@uni.edu'),
      clock: () => now,
    );
    state.startTerm(
      Term(
        name: 'Mine',
        start: DateTime(2026, 10, 1),
        end: DateTime(2026, 12, 1),
        startingBalance: 900,
      ),
      const [],
    );
    state.addIncome(
      name: 'Job',
      amount: 100,
      frequency: IncomeFrequency.weekly,
      firstDate: now,
    );
    await pumpEventQueue(times: 100);

    await state.eraseEverything();
    expect(state.user, isNull);
    expect(state.needsSetup, isTrue);
    expect(state.incomes, isEmpty);

    repo = await reopen(repo);
    expect(await repo.currentUser(), isNull);
    final data = await repo.load();
    expect(data.needsSetup, isTrue);
    expect(data.term.name, 'Fall term'); // demo again, until set up
    expect(data.incomes, isEmpty);
  });

  test('custom categories are saved, ordered by use, and deletable', () async {
    var repo = openRepo();
    var state = AppState(repository: repo, data: await repo.load());
    final smoke = state.addCustomCategory(name: 'Cigarettes', emoji: '🚬');
    final games = state.addCustomCategory(name: 'Games', emoji: '🎮');
    state.addExpense(
      amount: 12,
      category: ExpenseCategory.other,
      isNeed: false,
      custom: smoke,
    );
    await pumpEventQueue(times: 100);

    repo = await reopen(repo);
    var data = await repo.load();
    // Used most recently, so first.
    expect(data.customCategories.map((c) => c.name), ['Cigarettes', 'Games']);
    final logged = data.expenses.singleWhere((e) => e.custom != null);
    expect(logged.custom?.id, smoke.id);
    expect(logged.title, 'Cigarettes');

    state = AppState(repository: repo, data: data);
    state.updateCustomCategory(games.copyWith(name: 'Gaming'));
    state.deleteCustomCategory(smoke.id);
    await pumpEventQueue(times: 100);

    repo = await reopen(repo);
    data = await repo.load();
    expect(data.customCategories.map((c) => c.name), ['Gaming']);
    final moved = data.expenses.singleWhere((e) => e.id == logged.id);
    expect(moved.custom, isNull);
    expect(moved.category, ExpenseCategory.other);
    expect(moved.note, 'Cigarettes');
  });

  test('a version 5 database upgrades with no savings goal', () async {
    var repo = openRepo();
    await repo.load();
    await repo.close();
    open.remove(repo);

    final db = RunwayDatabase(NativeDatabase(file));
    await dropSavingsColumns(db);
    await db.customStatement('PRAGMA user_version = 5');
    await db.close();

    repo = openRepo();
    final data = await repo.load();
    expect(data.term.savingsGoal, 0);
    expect(data.savingsAsked, isFalse);
    await repo.saveTerm(data.term.copyWith(savingsGoal: 50));
    expect((await repo.load()).term.savingsGoal, 50);
  });

  test(
    'a version 4 database upgrades and can save custom categories',
    () async {
      var repo = openRepo();
      await repo.load();
      await repo.addExpense(expense('old', 3, note: 'From v4'));
      await repo.close();
      open.remove(repo);

      final db = RunwayDatabase(NativeDatabase(file));
      await dropSavingsColumns(db);
      await db.customStatement(
        'ALTER TABLE expenses DROP COLUMN custom_category_id',
      );
      await db.customStatement('DROP TABLE custom_categories');
      await db.customStatement('PRAGMA user_version = 4');
      await db.close();

      repo = openRepo();
      final data = await repo.load();
      expect(data.expenses.singleWhere((e) => e.id == 'old').note, 'From v4');
      expect(data.customCategories, isEmpty);
      await repo.addCustomCategory(
        const CustomCategory(id: 'c1', emoji: '🚬', name: 'Cigarettes'),
      );
      expect((await repo.load()).customCategories.single.name, 'Cigarettes');
    },
  );

  test('a version 1 database upgrades without losing data', () async {
    var repo = openRepo();
    await repo.load();
    await repo.addExpense(expense('old', 7.25, note: 'From v1'));
    await repo.close();
    open.remove(repo);

    // Turn the file back into the version 1 schema.
    final db = RunwayDatabase(NativeDatabase(file));
    await dropSavingsColumns(db);
    await db.customStatement(
      'ALTER TABLE expenses DROP COLUMN custom_category_id',
    );
    await db.customStatement('DROP TABLE custom_categories');
    await db.customStatement('DROP TABLE incomes');
    await db.customStatement('ALTER TABLE expenses DROP COLUMN is_planned');
    await db.customStatement('ALTER TABLE upcoming_costs DROP COLUMN bill_id');
    await db.customStatement('DROP TABLE repeating_bills');
    await db.customStatement('ALTER TABLE terms DROP COLUMN period');
    await db.customStatement('PRAGMA user_version = 1');
    await db.close();

    repo = openRepo();
    final data = await repo.load();
    final old = data.expenses.singleWhere((e) => e.id == 'old');
    expect(old.note, 'From v1');
    expect(old.planned, isFalse);
    await repo.addIncome(
      Income(
        id: 'new',
        name: 'Stipend',
        amount: 80,
        frequency: IncomeFrequency.monthly,
        firstDate: DateTime(2026, 10, 15),
      ),
    );
    expect((await repo.load()).incomes.single.name, 'Stipend');
  });

  /// Changes the file with plain SQLite: no app, so no upgrade runs.
  void editFile(void Function(Database db) change) {
    final db = sqlite3.open(file.path);
    try {
      change(db);
    } finally {
      db.close();
    }
  }

  Future<int> userVersion() async {
    final raw = sqlite3.open(file.path);
    try {
      return raw.userVersion;
    } finally {
      raw.close();
    }
  }

  group('upgrades that go wrong', () {
    test('an upgrade cut short finishes on the next launch', () async {
      var repo = openRepo();
      await repo.load();
      await repo.close();
      open.remove(repo);

      // An old build died after adding the first of schema 6's columns,
      // before the version was stamped: "duplicate column" on every
      // launch after that.
      editFile((db) {
        db.execute('ALTER TABLE terms DROP COLUMN saved_cents');
        db.execute('PRAGMA user_version = 5');
      });

      repo = openRepo();
      final data = await repo.load();
      expect(data.term.name, 'Fall term');
      await repo.saveTerm(data.term.copyWith(savingsGoal: 40));
      expect((await repo.load()).term.savingsGoal, 40);
      expect(await userVersion(), 8);
    });

    test('a failed upgrade leaves the old version to try again', () async {
      var repo = openRepo();
      await repo.load();
      await repo.close();
      open.remove(repo);
      editFile((db) {
        db.execute('DROP TABLE jar_deposits');
        db.execute('DROP TABLE savings_jars');
        // A date schema 8 can't read: the upgrade fails after schema 7's
        // tables were made.
        db.execute("UPDATE terms SET start = 'garbled'");
        db.execute('PRAGMA user_version = 6');
      });

      repo = openRepo();
      await expectLater(repo.load(), throwsA(isA<FormatException>()));
      await repo.close();
      open.remove(repo);
      // Rolled back as a whole: still version 6, no jar tables.
      expect(await userVersion(), 6);
      final raw = sqlite3.open(file.path);
      expect(
        raw.select(
          "SELECT name FROM sqlite_master WHERE name = 'savings_jars'",
        ),
        isEmpty,
      );
      raw.close();

      editFile(
        (db) => db.execute(
          "UPDATE terms SET start = '2026-08-23T00:00:00.000 -04:00'",
        ),
      );
      repo = openRepo();
      expect((await repo.load()).jars, isEmpty);
      expect(await userVersion(), 8);
    });

    test('an older build in between, then this one again', () async {
      var repo = openRepo();
      await repo.load();
      await repo.close();
      open.remove(repo);
      // Build 7 opens a version 8 file: it stamps 7 and saves a date its
      // own way (local midnight with the offset).
      editFile((db) {
        db.execute('PRAGMA user_version = 7');
        db.execute(
          "UPDATE terms SET \"end\" = '2027-01-15T00:00:00.000 -05:00'",
        );
      });

      repo = openRepo();
      final data = await repo.load();
      expect(data.term.end, DateTime(2027, 1, 15));
      expect(data.term.start, DateTime(2026, 8, 23));
      expect(await userVersion(), 8);
    });

    test('a database from a newer Runway is left alone', () async {
      var repo = openRepo();
      await repo.load();
      await repo.close();
      open.remove(repo);
      editFile((db) => db.execute('PRAGMA user_version = 9'));

      repo = openRepo();
      await expectLater(repo.load(), throwsA(isA<DatabaseTooNewException>()));
      await repo.close();
      open.remove(repo);
      expect(await userVersion(), 9);
    });
  });

  group('calendar dates and time zones', () {
    Future<List<String>> stored(String sql) async {
      final raw = sqlite3.open(file.path);
      try {
        return [for (final r in raw.select(sql)) r.values.first as String];
      } finally {
        raw.close();
      }
    }

    test('are saved as the day itself, not a moment in this zone', () async {
      var repo = openRepo();
      await repo.load();
      await repo.startTerm(
        Term(
          name: 'Fall',
          start: DateTime(2026, 9, 1),
          end: DateTime(2026, 12, 15),
          startingBalance: 1000,
        ),
        [
          UpcomingCost(
            id: 'rent',
            emoji: '🏠',
            name: 'Rent',
            amount: 500,
            dueDate: DateTime(2026, 11, 1),
          ),
        ],
      );
      await repo.addIncome(
        Income(
          id: 'pay',
          name: 'Job',
          amount: 300,
          frequency: IncomeFrequency.biweekly,
          firstDate: DateTime(2026, 9, 4),
        ),
      );
      await repo.stopIncome('pay', DateTime(2026, 11, 27));
      await repo.close();
      open.remove(repo);

      // Text with no zone in it reads as the same day anywhere.
      expect(
        await stored('SELECT start FROM terms WHERE archived_at IS NULL'),
        ['2026-09-01T00:00:00.000Z'],
      );
      expect(
        await stored("SELECT due_date FROM upcoming_costs WHERE id = 'rent'"),
        ['2026-11-01T00:00:00.000Z'],
      );
      expect(await stored('SELECT first_date || ends_on FROM incomes'), [
        '2026-09-04T00:00:00.000Z2026-11-27T00:00:00.000Z',
      ]);

      repo = openRepo();
      final data = await repo.load();
      expect(data.term.start, DateTime(2026, 9, 1));
      expect(data.term.end, DateTime(2026, 12, 15));
      expect(data.upcoming.single.dueDate, DateTime(2026, 11, 1));
      expect(data.incomes.single.firstDate, DateTime(2026, 9, 4));
      expect(data.incomes.single.endsOn, DateTime(2026, 11, 27));
    });

    test('saved in New York before schema 8 read the same in LA', () async {
      var repo = openRepo();
      await repo.load();
      await repo.close();
      open.remove(repo);
      // What build 7 wrote at New York midnight. Read as moments, LA (or
      // any zone west of New York) saw each a day early.
      editFile((db) {
        db.execute(
          "UPDATE terms SET start = '2026-09-01T00:00:00.000 -04:00', "
          "\"end\" = '2026-12-15T00:00:00.000 -05:00'",
        );
        db.execute(
          "UPDATE upcoming_costs SET due_date = "
          "'2026-11-01T00:00:00.000 -04:00' WHERE id = 'phone'",
        );
        db.execute('PRAGMA user_version = 7');
      });

      repo = openRepo();
      final data = await repo.load();
      expect(data.term.start, DateTime(2026, 9, 1));
      expect(data.term.end, DateTime(2026, 12, 15));
      expect(
        data.upcoming.singleWhere((c) => c.id == 'phone').dueDate,
        DateTime(2026, 11, 1),
      );
      await repo.close();
      open.remove(repo);
      expect(await stored('SELECT start FROM terms'), [
        '2026-09-01T00:00:00.000Z',
      ]);
    });

    test('the upgrade reads each kind of old value', () {
      String day(Object v) => RunwayDatabase.utcDayText(v);
      expect(day('2026-09-01T00:00:00.000 -04:00'), '2026-09-01T00:00:00.000Z');
      expect(day('2026-09-01T00:00:00.000 +09:00'), '2026-09-01T00:00:00.000Z');
      // Santiago's midnight that doesn't exist: still the day picked.
      expect(day('2026-09-06T01:00:00.000 -03:00'), '2026-09-06T00:00:00.000Z');
      // Already converted: left alone, so converting twice is safe.
      expect(day('2026-09-01T00:00:00.000Z'), '2026-09-01T00:00:00.000Z');
      // A moment with no saved zone is read in this phone's zone.
      final noon = DateTime(2026, 9, 1, 12);
      expect(day(noon.toUtc().toIso8601String()), '2026-09-01T00:00:00.000Z');
      expect(
        day(noon.millisecondsSinceEpoch ~/ 1000),
        '2026-09-01T00:00:00.000Z',
      );
    });

    test('a snapshot from a schema 7 phone keeps its dates', () async {
      final repo = openRepo();
      await repo.load();
      final snapshot = await repo.exportSnapshot();
      final tables = (snapshot['tables']! as Map<String, Object?>).map(
        (k, v) => MapEntry(k, [
          for (final r in v! as List)
            Map<String, Object?>.of((r as Map).cast<String, Object?>()),
        ]),
      );
      // Schema 7 phones sent local midnight as a moment.
      final local = DateTime(2026, 9, 1).millisecondsSinceEpoch;
      for (final t in tables['terms']!) {
        t['start'] = local;
      }
      await repo.importSnapshot({'schema': 7, 'tables': tables});
      expect((await repo.load()).term.start, DateTime(2026, 9, 1));
    });
  });

  group('the demo\'s sample people', () {
    Future<void> toVersion7({required bool setUp}) async {
      var repo = openRepo();
      await repo.load();
      await repo.close();
      open.remove(repo);
      editFile((db) {
        if (setUp) {
          db.execute(
            "INSERT INTO meta VALUES ('set_up_at', '2026-09-01T10:00:00')",
          );
        }
        db.execute('PRAGMA user_version = 7');
      });
    }

    test('are removed from budgets set up before schema 8', () async {
      await toVersion7(setUp: true);
      final data = await openRepo().load();
      expect(data.friends, isEmpty);
      expect(data.splits, isEmpty);
    });

    test('stay while it is still the demo', () async {
      await toVersion7(setUp: false);
      final data = await openRepo().load();
      expect(data.friends.map((f) => f.id), ['maya', 'aarav', 'jules']);
      expect(data.splits.map((s) => s.id), ['pizza', 'wifi']);
    });

    test('are kept if the friends aren\'t just the samples', () async {
      await toVersion7(setUp: true);
      editFile((db) {
        db.execute("INSERT INTO friends VALUES ('sam', 3, 'Sam', '🐙', 0, '')");
        db.execute('PRAGMA user_version = 7');
      });
      final data = await openRepo().load();
      expect(data.friends, hasLength(4));
    });
  });

  group('a change to something that isn\'t saved', () {
    test('fails instead of looking saved', () async {
      final repo = openRepo();
      await repo.load();
      Matcher fails() => throwsA(isA<NothingToUpdateException>());
      await expectLater(repo.updateExpense(expense('gone', 5)), fails());
      await expectLater(repo.restoreExpense('gone'), fails());
      await expectLater(repo.settleSplit('gone'), fails());
      await expectLater(
        repo.updateUpcomingCost(
          UpcomingCost(
            id: 'gone',
            emoji: '📌',
            name: 'Gone',
            amount: 5,
            dueDate: DateTime(2026, 11, 1),
          ),
        ),
        fails(),
      );
      // Ones that are there still save.
      await repo.settleSplit('pizza');
      await repo.restoreExpense('seed-today');
    });

    test('is undone on screen and the user is told', () async {
      final repo = openRepo();
      final data = await repo.load();
      data.splits.add(
        const BillSplit(
          id: 'ghost',
          person: 'Sam',
          amount: 8,
          note: 'Never saved',
          theyOweYou: true,
        ),
      );
      final state = AppState(repository: repo, data: data, clock: () => now);
      addTearDown(state.dispose);
      final problems = <SaveProblem>[];
      state.problems.listen(problems.add);
      state.settleSplit('ghost');
      await pumpEventQueue(times: 100);
      expect(problems, [SaveProblem.undone]);
    });
  });

  test('a version 2 database upgrades with every term a semester', () async {
    var repo = openRepo();
    await repo.load();
    await repo.close();
    open.remove(repo);

    final db = RunwayDatabase(NativeDatabase(file));
    await dropSavingsColumns(db);
    await db.customStatement(
      'ALTER TABLE expenses DROP COLUMN custom_category_id',
    );
    await db.customStatement('DROP TABLE custom_categories');
    await db.customStatement('ALTER TABLE upcoming_costs DROP COLUMN bill_id');
    await db.customStatement('DROP TABLE repeating_bills');
    await db.customStatement('ALTER TABLE terms DROP COLUMN period');
    await db.customStatement('PRAGMA user_version = 2');
    await db.close();

    repo = openRepo();
    final term = (await repo.load()).term;
    expect(term.name, 'Fall term');
    expect(term.period, BudgetPeriod.semester);
  });

  test('a month\'s savings are kept and the goal carries on', () async {
    var repo = openRepo();
    var clock = now;
    final state = AppState(
      repository: repo,
      data: await repo.load(),
      clock: () => clock,
    );
    state.startTerm(
      Term(
        name: 'October',
        start: DateTime(2026, 10, 1),
        end: DateTime(2026, 10, 31),
        startingBalance: 500,
        period: BudgetPeriod.monthly,
        savingsGoal: 100,
      ),
      const [],
    );
    state.addExpense(
      amount: 360,
      category: ExpenseCategory.groceries,
      isNeed: true,
    );
    clock = DateTime(2026, 11, 2, 9);
    state.startNewMonthIfDue();
    expect(state.totalSaved, 100);
    expect(state.term.startingBalance, 40); // leftover, not savings
    expect(state.term.savingsGoal, 100);
    await pumpEventQueue(times: 100);

    repo = await reopen(repo);
    final data = await repo.load();
    expect(data.term.savingsGoal, 100);
    expect(data.savingsAsked, isTrue);
    expect(data.savingsHistory.map((t) => (t.name, t.goal, t.saved)), [
      ('October', 100.0, 100.0),
    ]);
    final october = (await repo.history()).single;
    expect(summarize(october).leftOver, 40);
    expect(summarize(october).saved, 100);
  });

  test('a new semester keeps the old one\'s savings', () async {
    final repo = openRepo();
    final state = AppState(
      repository: repo,
      data: await repo.load(),
      clock: () => now,
    );
    state.startTerm(
      Term(
        name: 'Fall',
        start: DateTime(2026, 9, 1),
        end: DateTime(2026, 12, 15),
        startingBalance: 1000,
        savingsGoal: 200,
      ),
      const [],
    );
    state.addExpense(amount: 300, category: ExpenseCategory.fun, isNeed: false);
    expect(state.leftIfEndedNow, 500); // 700 − 200 saved

    state.startTerm(
      Term(
        name: 'Winter',
        start: DateTime(2026, 10, 2),
        end: DateTime(2027, 1, 31),
        startingBalance: 500,
      ),
      const [],
    );
    expect(state.totalSaved, 200);
    await pumpEventQueue(times: 100);
    expect((await repo.history()).single.saved, 200);
    expect((await repo.load()).savingsHistory.single.saved, 200);
  });

  test('a monthly budget starts the next month by itself', () async {
    var repo = openRepo();
    var clock = now;
    final state = AppState(
      repository: repo,
      data: await repo.load(),
      clock: () => clock,
    );
    state.startTerm(
      Term(
        name: 'October',
        start: DateTime(2026, 10, 1),
        end: DateTime(2026, 10, 31),
        startingBalance: 500,
        period: BudgetPeriod.monthly,
      ),
      [
        UpcomingCost(
          id: 'rent',
          emoji: '🏠',
          name: 'Rent',
          amount: 400,
          dueDate: DateTime(2026, 10, 28),
        ),
      ],
    );
    state.addIncome(
      name: 'Job',
      amount: 100,
      frequency: IncomeFrequency.weekly,
      firstDate: DateTime(2026, 10, 2), // 5 paydays in October
    );
    state.addIncome(
      name: 'Gift',
      amount: 20,
      frequency: IncomeFrequency.once,
      firstDate: DateTime(2026, 10, 2),
    );
    state.addExpense(
      amount: 1120,
      category: ExpenseCategory.groceries,
      isNeed: true,
    );
    state.startNewMonthIfDue(); // still October: nothing happens
    expect(state.term.name, 'October');

    clock = DateTime(2026, 11, 2, 9);
    state.startNewMonthIfDue();
    expect(state.term.name, 'November');
    expect(state.term.start, DateTime(2026, 11, 1));
    expect(state.term.end, DateTime(2026, 11, 30));
    expect(state.term.startingBalance, 0); // 500 + 520 − 1120 = −100
    expect(state.recentExpenses(), isEmpty);
    expect(state.comingUp.map((c) => (c.name, c.amount)), [
      ('Rent', 400.0),
      ('Overspent in October', 100.0),
    ]);
    expect(state.incomes.map((i) => i.name), ['Job']);
    // October's paydays stay with October; November's first is on the 6th.
    expect(state.snapshot.received, 0);
    expect(state.nextIncome?.date, DateTime(2026, 11, 6));
    await pumpEventQueue(times: 100);

    repo = await reopen(repo);
    final data = await repo.load();
    expect(data.term.name, 'November');
    expect(data.term.period, BudgetPeriod.monthly);
    expect(data.term.startingBalance, 0);
    expect(data.expenses, isEmpty);
    expect(data.upcoming.map((c) => c.name), ['Rent', 'Overspent in October']);
    expect(data.incomes.single.frequency, IncomeFrequency.weekly);
  });

  group('repeating bills', () {
    late DriftBudgetRepository repo;
    late AppState state;
    var clock = now;
    final rent = UpcomingCost(
      id: 'rent',
      emoji: '🏠',
      name: 'Rent',
      amount: 800,
      dueDate: DateTime(2026, 10, 5),
    );

    Future<void> start(Term term) async {
      clock = now;
      repo = openRepo();
      state = AppState(
        repository: repo,
        data: await repo.load(),
        clock: () => clock,
      );
      state.startTerm(term, const []);
      state.addUpcomingCost(rent, monthly: true);
    }

    Future<BudgetData> reload() async {
      await pumpEventQueue(times: 100);
      repo = await reopen(repo);
      return repo.load();
    }

    final semester = Term(
      name: 'Fall term',
      start: DateTime(2026, 9, 1),
      end: DateTime(2026, 12, 20),
      startingBalance: 5000,
    );

    test('a semester reserves every month of it up front', () async {
      await start(semester);
      expect(state.comingUp.map((c) => c.dueDate), [
        DateTime(2026, 10, 5),
        DateTime(2026, 11, 5),
        DateTime(2026, 12, 5),
      ]);
      expect(state.snapshot.available, 2600);

      final data = await reload();
      expect(data.upcoming.map((c) => c.billId).toSet(), {
        data.bills.single.id,
      });
      expect(data.bills.single.name, 'Rent');
      expect(data.bills.single.firstDue, DateTime(2026, 10, 5));
    });

    test('each month is paid or skipped on its own', () async {
      await start(semester);
      final months = state.comingUp;
      state.payUpcomingCost(months[0].id);
      state.deleteUpcomingCost(months[1].id); // skip November
      expect(state.comingUp.map((c) => c.id), [months[2].id]);
      expect(state.bills, hasLength(1));

      final data = await reload();
      expect(data.upcoming.map((c) => c.id), [months[2].id]);
      expect(data.bills, hasLength(1));
    });

    test('stopping it removes this month and later ones', () async {
      await start(semester);
      final months = state.comingUp;
      state.payUpcomingCost(months[0].id);
      state.deleteUpcomingCost(months[1].id, andLater: true);
      expect(state.comingUp, isEmpty);
      expect(state.bills, isEmpty);

      final data = await reload();
      expect(data.upcoming, isEmpty);
      expect(data.bills, isEmpty);
      expect(data.expenses.single.note, 'Rent'); // October's payment stays
    });

    test('a longer term reserves the months it gained', () async {
      await start(semester);
      state.updateTerm(
        Term(
          name: semester.name,
          start: semester.start,
          end: DateTime(2027, 1, 15),
          startingBalance: semester.startingBalance,
        ),
      );
      expect(state.comingUp.last.dueDate, DateTime(2027, 1, 5));
      expect((await reload()).upcoming, hasLength(4));
    });

    test('a monthly budget reserves it again each new month', () async {
      await start(
        Term(
          name: 'October',
          start: DateTime(2026, 10, 1),
          end: DateTime(2026, 10, 31),
          startingBalance: 2000,
          period: BudgetPeriod.monthly,
        ),
      );
      expect(state.comingUp.single.dueDate, DateTime(2026, 10, 5));
      state.payUpcomingCost(state.comingUp.single.id);

      clock = DateTime(2026, 12, 2, 9); // November skipped
      state.startNewMonthIfDue();
      expect(state.term.name, 'December');
      // November's rent wasn't marked paid, so it's still reserved.
      expect(state.comingUp.map((c) => c.dueDate), [
        DateTime(2026, 11, 5),
        DateTime(2026, 12, 5),
      ]);

      final data = await reload();
      expect(data.upcoming, hasLength(2));
      expect(data.bills, hasLength(1));
    });

    test('a new semester stops repeating bills', () async {
      await start(semester);
      state.startTerm(
        Term(
          name: 'Spring term',
          start: DateTime(2026, 10, 2),
          end: DateTime(2027, 5, 1),
          startingBalance: 100,
        ),
        const [],
      );
      expect(state.bills, isEmpty);
      final data = await reload();
      expect(data.bills, isEmpty);
      expect(data.upcoming, isEmpty);
    });
  });

  test('history lists finished terms and months, never the demo', () async {
    var clock = now;
    // The database stamps when a term ends, so it shares the app's clock.
    var repo = DriftBudgetRepository(
      RunwayDatabase(NativeDatabase(file)),
      clock: () => clock,
    );
    open.add(repo);
    final state = AppState(
      repository: repo,
      data: await repo.load(),
      clock: () => clock,
    );
    expect(await state.history(), isEmpty); // only the demo so far

    state.startTerm(
      Term(
        name: 'Summer',
        start: DateTime(2026, 9, 1),
        end: DateTime(2026, 9, 30),
        startingBalance: 300,
      ),
      const [],
    );
    state.addExpense(amount: 20, category: ExpenseCategory.fun, isNeed: false);
    state.addExpense(
      amount: 5,
      category: ExpenseCategory.coffee,
      isNeed: false,
    );
    // Deleted, so not part of history.
    state.deleteExpense(state.allExpenses.singleWhere((e) => e.amount == 5).id);
    expect(await state.history(), isEmpty); // Summer is still current

    state.startTerm(
      Term(
        name: 'October',
        start: DateTime(2026, 10, 1),
        end: DateTime(2026, 10, 31),
        startingBalance: 900,
        period: BudgetPeriod.monthly,
      ),
      const [],
    );
    state.addIncome(
      name: 'Job',
      amount: 100,
      frequency: IncomeFrequency.weekly,
      firstDate: DateTime(2026, 10, 2),
    );
    state.addExpense(
      amount: 40,
      category: ExpenseCategory.groceries,
      isNeed: true,
    );
    clock = DateTime(2026, 11, 3, 9);
    state.startNewMonthIfDue();

    // Read right away: history waits for the saves already in line.
    final past = await state.history();
    expect(past.map((p) => p.term.name), ['October', 'Summer']);
    final october = past.first;
    expect(october.term.period, BudgetPeriod.monthly);
    expect(october.expenses.map((e) => e.amount), [40]);
    expect(october.incomes.single.name, 'Job');
    expect(summarize(october).left, 1360); // 900 + 5 paydays − 40
    expect(past.last.expenses.map((e) => e.amount), [20]);

    repo = await reopen(repo);
    expect((await repo.history()).map((p) => p.term.name), [
      'October',
      'Summer',
    ]);
  });

  group('editing costs and pay', () {
    late DriftBudgetRepository repo;
    late AppState state;

    // Today is Fri Oct 2, 2026.
    Future<void> start() async {
      repo = openRepo();
      state = AppState(
        repository: repo,
        data: await repo.load(),
        clock: () => now,
      );
      state.startTerm(
        Term(
          name: 'Fall term',
          start: DateTime(2026, 9, 1),
          end: DateTime(2026, 12, 20),
          startingBalance: 3000,
        ),
        [
          UpcomingCost(
            id: 'my-flight', // the demo already has 'flight'
            emoji: '📌',
            name: 'Flight',
            amount: 300,
            dueDate: DateTime(2026, 12, 18),
          ),
        ],
      );
    }

    Future<BudgetData> reload() async {
      await pumpEventQueue(times: 100);
      repo = await reopen(repo);
      return repo.load();
    }

    test('a one-off cost gets a new name, amount and date', () async {
      await start();
      state.updateUpcomingCost(
        state.comingUp.single.copyWith(
          name: 'Flight home',
          amount: 260,
          dueDate: DateTime(2026, 12, 19),
        ),
      );
      expect(state.snapshot.available, 2740);

      final cost = (await reload()).upcoming.single;
      expect(cost.name, 'Flight home');
      expect(cost.amount, 260);
      expect(cost.dueDate, DateTime(2026, 12, 19));
    });

    test('a monthly bill changes from that month on', () async {
      await start();
      state.addUpcomingCost(
        UpcomingCost(
          id: 'x',
          emoji: '📌',
          name: 'Rent',
          amount: 800,
          dueDate: DateTime(2026, 10, 1),
        ),
        monthly: true,
      );
      final november = state.comingUp.firstWhere(
        (c) => c.dueDate == DateTime(2026, 11, 1),
      );
      state.updateBill(
        november.billId!,
        name: 'Rent (new lease)',
        amount: 850,
        from: november.dueDate,
      );
      List<String> rent(List<UpcomingCost> costs) => [
        for (final c in costs)
          if (c.repeats) '${c.dueDate.month}: ${c.name} ${c.amount}',
      ];
      expect(rent(state.comingUp), [
        '10: Rent 800.0', // overdue October keeps its amount
        '11: Rent (new lease) 850.0',
        '12: Rent (new lease) 850.0',
      ]);
      // Months reserved later use the new amount too.
      state.updateTerm(
        Term(
          name: 'Fall term',
          start: DateTime(2026, 9, 1),
          end: DateTime(2027, 1, 10),
          startingBalance: 3000,
        ),
      );
      expect(rent(state.comingUp).last, '1: Rent (new lease) 850.0');

      final data = await reload();
      expect(rent(data.upcoming), rent(state.comingUp));
      expect(data.bills.single.amount, 850);
    });

    test('a one-off payment that hasn\'t arrived moves and changes', () async {
      await start();
      state.addIncome(
        name: 'Scholarship',
        amount: 500,
        frequency: IncomeFrequency.once,
        firstDate: DateTime(2026, 10, 20),
      );
      final id = state.incomes.single.id;
      state.updateIncome(
        id,
        name: 'Merit scholarship',
        amount: 650,
        date: DateTime(2026, 10, 9),
      );
      expect(state.incomes.single.firstDate, DateTime(2026, 10, 9));
      expect(state.nextIncome?.income.amount, 650);

      final income = (await reload()).incomes.single;
      expect(income.name, 'Merit scholarship');
      expect(income.amount, 650);
      expect(income.firstDate, DateTime(2026, 10, 9));
    });

    test('a raise keeps the paydays already received', () async {
      await start();
      state.addIncome(
        name: 'Job',
        amount: 200,
        frequency: IncomeFrequency.weekly,
        firstDate: DateTime(2026, 9, 18), // Sep 18, 25, Oct 2 paid so far
      );
      final id = state.incomes.single.id;
      expect(state.snapshot.received, 600);
      expect(
        state.incomeChangeStarts(state.incomes.single, 250),
        DateTime(2026, 10, 9),
      );

      state.updateIncome(id, name: 'Job', amount: 250);
      expect(state.snapshot.received, 600); // the past didn't change
      expect(state.nextIncome?.date, DateTime(2026, 10, 9));
      expect(state.nextIncome?.income.amount, 250);
      expect(state.incomes.map((i) => (i.amount, i.endsOn)), [
        (200.0, DateTime(2026, 10, 2)),
        (250.0, null),
      ]);

      final data = await reload();
      expect(data.incomes.map((i) => (i.amount, i.endsOn)), [
        (200.0, DateTime(2026, 10, 2)),
        (250.0, null),
      ]);
      expect(data.incomes.last.firstDate, DateTime(2026, 10, 9));
    });

    test('renaming pay, or fixing a stopped one, edits it in place', () async {
      await start();
      state.addIncome(
        name: 'Job',
        amount: 200,
        frequency: IncomeFrequency.weekly,
        firstDate: DateTime(2026, 9, 18),
      );
      final id = state.incomes.single.id;
      state.updateIncome(id, name: 'Campus café', amount: 200);
      expect(state.incomes.single.name, 'Campus café');

      state.stopIncome(id);
      state.updateIncome(id, name: 'Campus café', amount: 180);
      expect(state.incomes, hasLength(1));
      expect(state.snapshot.received, 540); // 3 paydays, corrected

      final income = (await reload()).incomes.single;
      expect(income.amount, 180);
      expect(income.endsOn, DateTime(2026, 10, 2));
    });
  });

  test('a recap is offered once when a month ends', () async {
    var clock = DateTime(2026, 9, 1, 9);
    var repo = DriftBudgetRepository(
      RunwayDatabase(NativeDatabase(file)),
      clock: () => clock,
    );
    open.add(repo);
    var state = AppState(
      repository: repo,
      data: await repo.load(),
      clock: () => clock,
    );
    // First run ever: nothing to recap, and the starting point is noted.
    await state.checkForRecap();
    expect(state.pendingRecap.value, isNull);

    // Setting up replaces the demo: that's not worth a recap.
    clock = DateTime(2026, 9, 2, 10);
    state.startTerm(
      Term(
        name: 'September',
        start: DateTime(2026, 9, 1),
        end: DateTime(2026, 9, 30),
        startingBalance: 800,
        period: BudgetPeriod.monthly,
      ),
      const [],
    );
    await pumpEventQueue(times: 100);
    expect(state.pendingRecap.value, isNull);

    state.addExpense(amount: 50, category: ExpenseCategory.fun, isNeed: false);
    clock = DateTime(2026, 10, 1, 8);
    state.startNewMonthIfDue();
    await pumpEventQueue(times: 100);
    final september = state.pendingRecap.value!;
    expect(september.ended.term.name, 'September');
    expect(september.before, isNull); // nothing earlier to compare with

    // Shown: it's not offered again, even after relaunching.
    state.pendingRecap.value = null;
    state.recapShown(september.ended);
    await state.checkForRecap();
    expect(state.pendingRecap.value, isNull);
    await pumpEventQueue(times: 100);
    repo = await reopen(repo);
    state = AppState(
      repository: repo,
      data: await repo.load(),
      clock: () => clock,
    );
    await state.checkForRecap();
    expect(state.pendingRecap.value, isNull);

    // October ends: compared with September.
    clock = DateTime(2026, 11, 2, 8);
    state.startNewMonthIfDue();
    await pumpEventQueue(times: 100);
    final october = state.pendingRecap.value!;
    expect(october.ended.term.name, 'October');
    expect(october.before?.term.name, 'September');
  });

  test(
    'recaps never pop up for terms that ended before they existed',
    () async {
      var repo = openRepo();
      final state = AppState(
        repository: repo,
        data: await repo.load(),
        clock: () => now,
      );
      state.startTerm(
        Term(
          name: 'Summer',
          start: DateTime(2026, 6, 1),
          end: DateTime(2026, 8, 31),
          startingBalance: 100,
        ),
        const [],
      );
      state.startTerm(
        Term(
          name: 'Fall',
          start: DateTime(2026, 9, 1),
          end: DateTime(2026, 12, 20),
          startingBalance: 100,
        ),
        const [],
      );
      await pumpEventQueue(times: 100);
      // An older install: history exists, but recaps have never run.
      await repo.setRecapSeenUntil(DateTime(2000));
      await repo.close();
      open.remove(repo);
      final db = RunwayDatabase(NativeDatabase(file));
      await db.customStatement(
        "DELETE FROM meta WHERE key = 'recap_seen_until'",
      );
      await db.close();

      repo = openRepo();
      final updated = AppState(
        repository: repo,
        data: await repo.load(),
        clock: () => now,
      );
      await updated.checkForRecap();
      expect(updated.pendingRecap.value, isNull);
      await pumpEventQueue(times: 100); // the starting point saves in line
      expect(await repo.recapSeenUntil(), isNotNull);
    },
  );

  test('edited, deleted and restored expenses survive reopening', () async {
    var repo = openRepo();
    await repo.load();
    await repo.addExpense(expense('fix', 20, note: 'Typo'));
    await repo.addExpense(expense('gone', 5));
    await repo.addExpense(expense('back', 8));
    await repo.updateExpense(
      Expense(
        id: 'fix',
        amount: 2,
        category: ExpenseCategory.coffee,
        isNeed: false,
        date: now, // ignored: the original date stays
        note: 'Latte',
      ),
    );
    await repo.deleteExpense('gone');
    await repo.deleteExpense('back');
    await repo.restoreExpense('back');

    repo = await reopen(repo);
    final expenses = (await repo.load()).expenses;
    final fixed = expenses.singleWhere((e) => e.id == 'fix');
    expect(fixed.amount, 2);
    expect(fixed.category, ExpenseCategory.coffee);
    expect(fixed.isNeed, isFalse);
    expect(fixed.note, 'Latte');
    expect(fixed.date, now.add(const Duration(minutes: 5)));
    expect(expenses.map((e) => e.id), isNot(contains('gone')));
    expect(expenses.map((e) => e.id), contains('back'));
  });

  test('the app lock setting and your name survive reopening', () async {
    var repo = openRepo();
    expect((await repo.load()).appLock, isFalse);
    final state = AppState(
      repository: repo,
      data: await repo.load(),
      user: const UserProfile(name: 'Alex'),
      clock: () => now,
    );
    state.setAppLock(true);
    state.rename('Alexis');
    await pumpEventQueue(times: 100);

    repo = await reopen(repo);
    expect((await repo.load()).appLock, isTrue);
    expect((await repo.currentUser())?.name, 'Alexis');
  });

  test('a snapshot moves the whole budget to another device', () async {
    final phone = openRepo();
    await phone.load();
    await phone.addExpense(expense('ride', 12, note: 'Airport'));
    await phone.setAppLock(true);
    // Through JSON text, like the encrypted upload.
    final snapshot = jsonDecode(
      jsonEncode(await phone.exportSnapshot()),
    ) as Map<String, Object?>;

    final other = DriftBudgetRepository(
      RunwayDatabase(NativeDatabase(File('${dir.path}/other.sqlite'))),
      clock: () => now,
    );
    addTearDown(other.close);
    await other.load();
    await other.setCurrentUser(const UserProfile(name: 'Bea'));
    await other.importSnapshot(snapshot);

    final mine = await phone.load();
    final theirs = await other.load();
    expect(theirs.term.name, mine.term.name);
    expect(theirs.term.startingBalance, mine.term.startingBalance);
    expect(
      theirs.expenses.map((e) => (e.id, e.amount, e.note)),
      unorderedEquals(mine.expenses.map((e) => (e.id, e.amount, e.note))),
    );
    expect(theirs.upcoming.length, mine.upcoming.length);
    expect(theirs.splits.length, mine.splits.length);
    expect(theirs.challengeStart, mine.challengeStart);
    // Device-only things stay put.
    expect(theirs.appLock, isFalse);
    expect((await other.currentUser())?.name, 'Bea');
    expect(await other.exportSnapshot(), snapshot);
  });

  group('savings jars', () {
    SavingsJar wallet() => SavingsJar(
      id: 'wallet',
      name: 'Dior wallet',
      target: 500,
      createdAt: now,
    );
    JarDeposit deposit(String id, double amount) => JarDeposit(
      id: id,
      jarId: 'wallet',
      amount: amount,
      date: now.add(const Duration(minutes: 1)),
    );

    test('a jar and its money survive a relaunch', () async {
      var repo = openRepo();
      await repo.load();
      await repo.addJar(wallet());
      await repo.addJarDeposit(deposit('d1', 80));
      await repo.addJarDeposit(deposit('d2', 45.5));

      repo = await reopen(repo);
      final data = await repo.load();
      final jar = data.jars.single;
      expect((jar.name, jar.target, jar.saved), ('Dior wallet', 500, 125.5));
      expect(data.jarDeposits.map((d) => d.amount), [80, 45.5]);
    });

    test('buying ends the jar and logs the purchase, together', () async {
      final repo = openRepo();
      await repo.load();
      await repo.addJar(wallet());
      await repo.addJarDeposit(deposit('d1', 500));
      await repo.endJar(
        'wallet',
        bought: true,
        takenOut: deposit('out', -500),
        purchase: expense('wallet-buy', 500, note: 'Dior wallet'),
      );

      final data = await repo.load();
      expect(data.jars, isEmpty);
      // The money that came back still counts for this term's numbers.
      expect(data.jarDeposits.map((d) => d.amount), [500, -500]);
      expect(data.expenses.where((e) => e.note == 'Dior wallet'), hasLength(1));
    });

    test('jars move to another device with the budget', () async {
      final phone = openRepo();
      await phone.load();
      await phone.addJar(wallet());
      await phone.addJarDeposit(deposit('d1', 80));
      final snapshot = jsonDecode(
        jsonEncode(await phone.exportSnapshot()),
      ) as Map<String, Object?>;

      final other = DriftBudgetRepository(
        RunwayDatabase(NativeDatabase(File('${dir.path}/other.sqlite'))),
        clock: () => now,
      );
      addTearDown(other.close);
      await other.load();
      await other.importSnapshot(snapshot);
      final jar = (await other.load()).jars.single;
      expect((jar.name, jar.saved), ('Dior wallet', 80));
    });

    test('a schema 6 snapshot (before jars) still imports', () async {
      final repo = openRepo();
      await repo.load();
      final snapshot = await repo.exportSnapshot();
      final tables = Map.of(snapshot['tables']! as Map<String, Object?>)
        ..remove('savings_jars')
        ..remove('jar_deposits');
      await repo.importSnapshot({'schema': 6, 'tables': tables});
      expect((await repo.load()).jars, isEmpty);
    });

    test('a version 6 database upgrades and can save jars', () async {
      var repo = openRepo();
      await repo.load();
      await repo.close();
      open.remove(repo);

      final db = RunwayDatabase(NativeDatabase(file));
      await db.customStatement('DROP TABLE jar_deposits');
      await db.customStatement('DROP TABLE savings_jars');
      await db.customStatement('PRAGMA user_version = 6');
      await db.close();

      repo = openRepo();
      expect((await repo.load()).jars, isEmpty);
      await repo.addJar(wallet());
      expect((await repo.load()).jars.single.name, 'Dior wallet');
    });

    test('erasing everything removes jars too', () async {
      final repo = openRepo();
      await repo.load();
      await repo.addJar(wallet());
      await repo.addJarDeposit(deposit('d1', 80));
      await repo.eraseEverything();
      final data = await repo.load();
      expect(data.jars, isEmpty);
      expect(data.jarDeposits, isEmpty);
    });
  });

  test('a snapshot from a newer app is refused', () async {
    final repo = openRepo();
    await repo.load();
    await expectLater(
      repo.importSnapshot({'schema': 999, 'tables': <String, Object?>{}}),
      throwsA(isA<SnapshotTooNewException>()),
    );
  });

  group('when a save fails', () {
    late _FlakyRepository repo;
    late AppState state;
    late List<SaveProblem> problems;

    setUp(() async {
      repo = _FlakyRepository(
        RunwayDatabase(NativeDatabase(file)),
        clock: () => now,
      );
      state = AppState(
        repository: repo,
        data: await repo.load(),
        clock: () => now,
      );
      problems = [];
      state.problems.listen(problems.add);
    });

    tearDown(() async {
      state.dispose();
      await repo.close();
    });

    test('the change is undone and the user is told', () async {
      final before = state.allExpenses.length;
      final safe = state.snapshot.safeToSpendToday;
      repo.failWrites = true;
      state.addExpense(
        amount: 40,
        category: ExpenseCategory.fun,
        isNeed: false,
      );
      expect(state.allExpenses.length, before + 1); // optimistic

      await pumpEventQueue(times: 100);
      expect(state.allExpenses.length, before);
      expect(state.snapshot.safeToSpendToday, closeTo(safe, 1e-9));
      expect(problems, [SaveProblem.undone]);
    });

    test('changes that did save are kept', () async {
      state.addExpense(
        amount: 3,
        category: ExpenseCategory.coffee,
        isNeed: false,
      );
      // Saves run in order after the call, so pick the failure by amount.
      repo.failAmount = 40;
      state.addExpense(
        amount: 40,
        category: ExpenseCategory.fun,
        isNeed: false,
      );
      state.addExpense(
        amount: 7,
        category: ExpenseCategory.transit,
        isNeed: true,
      );

      await pumpEventQueue(times: 100);
      final amounts = state.recentExpenses(3).map((e) => e.amount);
      expect(amounts, containsAll([3, 7]));
      expect(amounts, isNot(contains(40)));
      expect(problems, [SaveProblem.undone]);
    });
  });
}

/// Saves to a real database, but [failWrites] makes new expenses fail to
/// save, like a full disk would; [failAmount] fails only that amount.
class _FlakyRepository extends DriftBudgetRepository {
  _FlakyRepository(super.db, {super.clock});

  bool failWrites = false;
  double? failAmount;

  @override
  Future<void> addExpense(Expense expense) async {
    if (failWrites || expense.amount == failAmount) {
      throw StateError('disk full');
    }
    await super.addExpense(expense);
  }
}
