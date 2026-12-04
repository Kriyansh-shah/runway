/// On-device SQLite database (via drift). Tables mirror the models in
/// `models.dart`; [DriftBudgetRepository] maps between the two.
///
/// After changing a table, regenerate `database.g.dart`:
///   dart run build_runner build
/// and add a migration step if you bumped [RunwayDatabase.schemaVersion].
library;

import 'package:drift/drift.dart';

import 'device_database.dart'
    if (dart.library.js_interop) 'device_database_web.dart';
import 'models.dart';
import 'repository.dart' show MockBudgetRepository;

part 'database.g.dart';

/// Money is stored as integer cents everywhere to avoid floating-point drift.
@DataClassName('TermRow')
class Terms extends Table {
  IntColumn get id => integer().autoIncrement()();
  TextColumn get name => text()();
  DateTimeColumn get start => dateTime()();
  DateTimeColumn get end => dateTime()();
  IntColumn get startingBalanceCents => integer()();

  /// Stored by enum *name* (added in schema 3; older terms are semesters).
  TextColumn get period => textEnum<BudgetPeriod>().withDefault(
    Constant(BudgetPeriod.semester.name),
  )();

  /// Set when a term is finished; the current term has this null.
  DateTimeColumn get archivedAt => dateTime().nullable()();

  /// Money to save this term (added in schema 6).
  IntColumn get savingsGoalCents => integer().withDefault(const Constant(0))();

  /// How much of the goal was kept, set when the term is archived (added
  /// in schema 6).
  IntColumn get savedCents => integer().nullable()();
}

@DataClassName('ExpenseRow')
class Expenses extends Table {
  TextColumn get id => text()();
  IntColumn get termId => integer().references(Terms, #id)();
  IntColumn get amountCents => integer()();

  /// Stored by enum *name* — rename values only together with a migration.
  TextColumn get category => textEnum<ExpenseCategory>()();
  BoolColumn get isNeed => boolean()();
  TextColumn get note => text().nullable()();
  DateTimeColumn get createdAt => dateTime()();

  /// Paid from a reserved upcoming cost (added in schema 2).
  BoolColumn get isPlanned => boolean().withDefault(const Constant(false))();

  /// Soft delete, so a future "Undo" can bring it back.
  DateTimeColumn get deletedAt => dateTime().nullable()();

  /// The person's own category (added in schema 5); [category] is then
  /// `other`, which is where the expense stays if the category is deleted.
  TextColumn get customCategoryId =>
      text().nullable().references(CustomCategories, #id)();

  @override
  Set<Column<Object>> get primaryKey => {id};
}

/// A category the person made, like 🚬 Cigarettes (added in schema 5).
@DataClassName('CustomCategoryRow')
class CustomCategories extends Table {
  TextColumn get id => text()();
  TextColumn get emoji => text()();
  TextColumn get name => text()();
  DateTimeColumn get createdAt => dateTime()();

  /// Last time an expense was logged in it; the picker shows these first.
  DateTimeColumn get lastUsedAt => dateTime().nullable()();

  @override
  Set<Column<Object>> get primaryKey => {id};
}

@DataClassName('UpcomingCostRow')
class UpcomingCosts extends Table {
  TextColumn get id => text()();
  IntColumn get termId => integer().references(Terms, #id)();
  TextColumn get emoji => text()();
  TextColumn get name => text()();
  IntColumn get amountCents => integer()();
  DateTimeColumn get dueDate => dateTime()();
  DateTimeColumn get paidAt => dateTime().nullable()();

  /// One month of a repeating bill (added in schema 4); null for one-offs.
  TextColumn get billId => text().nullable().references(RepeatingBills, #id)();

  @override
  Set<Column<Object>> get primaryKey => {id};
}

/// A bill due every month. Each month's bill is an [UpcomingCosts] row
/// pointing back here; this row is how next month's gets made.
@DataClassName('RepeatingBillRow')
class RepeatingBills extends Table {
  TextColumn get id => text()();
  TextColumn get emoji => text()();
  TextColumn get name => text()();
  IntColumn get amountCents => integer()();
  DateTimeColumn get firstDue => dateTime()();
  DateTimeColumn get createdAt => dateTime()();

  /// Set when the bill is stopped; no more months are reserved after it.
  DateTimeColumn get endedAt => dateTime().nullable()();

  @override
  Set<Column<Object>> get primaryKey => {id};
}

/// Money coming in. A row is one payment ([IncomeFrequency.once]) or a
/// repeating schedule; paydays are worked out from it, never stored.
@DataClassName('IncomeRow')
class Incomes extends Table {
  TextColumn get id => text()();
  IntColumn get termId => integer().references(Terms, #id)();
  TextColumn get name => text()();
  IntColumn get amountCents => integer()();

  /// Stored by enum *name* — rename values only together with a migration.
  TextColumn get frequency => textEnum<IncomeFrequency>()();
  DateTimeColumn get firstDate => dateTime()();

  /// Set when a repeating payment is stopped; paydays up to it still count.
  DateTimeColumn get endsOn => dateTime().nullable()();
  DateTimeColumn get createdAt => dateTime()();

  /// Soft delete: removed by mistake, so none of its payments count.
  DateTimeColumn get deletedAt => dateTime().nullable()();

  @override
  Set<Column<Object>> get primaryKey => {id};
}

@DataClassName('BillSplitRow')
class BillSplits extends Table {
  TextColumn get id => text()();
  TextColumn get person => text()();
  IntColumn get amountCents => integer()();
  TextColumn get note => text()();
  BoolColumn get theyOweYou => boolean()();
  DateTimeColumn get createdAt => dateTime()();

  /// Settled splits are kept for history, just hidden.
  DateTimeColumn get settledAt => dateTime().nullable()();

  @override
  Set<Column<Object>> get primaryKey => {id};
}

/// Mock squad for now; replaced by Supabase sync later (see ROADMAP.md).
@DataClassName('FriendRow')
class Friends extends Table {
  TextColumn get id => text()();
  IntColumn get position => integer()();
  TextColumn get name => text()();
  TextColumn get emoji => text()();
  IntColumn get streak => integer()();

  /// Challenge days as "1101": 1 = stayed delivery-free.
  TextColumn get noDeliveryDays => text()();

  @override
  Set<Column<Object>> get primaryKey => {id};
}

/// The signed-in user. At most one row (id = 1).
@DataClassName('SessionRow')
class Sessions extends Table {
  IntColumn get id => integer()();
  TextColumn get name => text()();
  TextColumn get email => text()();
  DateTimeColumn get signedInAt => dateTime()();

  @override
  Set<Column<Object>> get primaryKey => {id};
}

/// Something the person is saving up for (added in schema 7). Open while
/// [endedAt] is null; then [outcome] says whether it was bought or dropped.
@DataClassName('SavingsJarRow')
class SavingsJars extends Table {
  TextColumn get id => text()();
  TextColumn get name => text()();
  IntColumn get targetCents => integer()();
  DateTimeColumn get createdAt => dateTime()();
  DateTimeColumn get endedAt => dateTime().nullable()();

  /// 'bought' or 'dropped'.
  TextColumn get outcome => text().nullable()();

  @override
  Set<Column<Object>> get primaryKey => {id};
}

/// Money moved into a jar on [date]; negative when taken back out
/// (added in schema 7).
@DataClassName('JarDepositRow')
class JarDeposits extends Table {
  TextColumn get id => text()();
  TextColumn get jarId => text().references(SavingsJars, #id)();
  IntColumn get amountCents => integer()();
  DateTimeColumn get date => dateTime()();

  @override
  Set<Column<Object>> get primaryKey => {id};
}

/// Small key/value settings (e.g. when demo data was seeded).
@DataClassName('MetaRow')
class Meta extends Table {
  TextColumn get key => text()();
  TextColumn get value => text()();

  @override
  Set<Column<Object>> get primaryKey => {key};
}

@DriftDatabase(
  tables: [
    Terms,
    Expenses,
    CustomCategories,
    UpcomingCosts,
    RepeatingBills,
    Incomes,
    BillSplits,
    Friends,
    Sessions,
    Meta,
    SavingsJars,
    JarDeposits,
  ],
)
class RunwayDatabase extends _$RunwayDatabase {
  RunwayDatabase(super.executor);

  /// The app's real database: `runway.sqlite` in the app's private support
  /// directory, encrypted on phones (see `device_database.dart`). Queries
  /// run on a background isolate.
  static Future<RunwayDatabase> onDevice() async =>
      RunwayDatabase(await openDeviceDatabase());

  @override
  int get schemaVersion => 8;

  /// Date-only columns: calendar days with no time of day, stored as UTC
  /// midnight (from schema 8) so they read back as the same day in any
  /// time zone. Every other date column is a real moment (when something
  /// was logged, paid, settled, ended or used, a jar deposit included) and
  /// is stored as that instant.
  static const dateOnlyColumns = {
    'terms': ['start', 'end'],
    'upcoming_costs': ['due_date'],
    'repeating_bills': ['first_due'],
    'incomes': ['first_date', 'ends_on'],
  };

  @override
  MigrationStrategy get migration => MigrationStrategy(
    onCreate: (m) => m.createAll(),
    // One step per version, oldest first, so any old install can catch up.
    //
    // Drift runs this outside a transaction and stamps the new version only
    // afterwards, so it's all one transaction (the version stamped inside
    // it) and every step is safe to run twice: an upgrade cut short, or a
    // file an older build opened in between, upgrades cleanly next launch.
    onUpgrade: (m, from, to) async {
      // An older build over a newer file: its tables may have columns and
      // meanings this build doesn't know. The file is left untouched (no
      // version stamped) and the startup screen asks to update Runway.
      if (from > to) throw DatabaseTooNewException(from, to);
      await transaction(() async {
        if (from < 2) {
          await m.createTable(incomes);
          await _addColumnOnce(m, expenses, expenses.isPlanned);
        }
        if (from < 3) {
          await _addColumnOnce(m, terms, terms.period);
        }
        if (from < 4) {
          await m.createTable(repeatingBills);
          await _addColumnOnce(m, upcomingCosts, upcomingCosts.billId);
        }
        if (from < 5) {
          await m.createTable(customCategories);
          await _addColumnOnce(m, expenses, expenses.customCategoryId);
        }
        if (from < 6) {
          await _addColumnOnce(m, terms, terms.savingsGoalCents);
          await _addColumnOnce(m, terms, terms.savedCents);
        }
        if (from < 7) {
          await m.createTable(savingsJars);
          await m.createTable(jarDeposits);
        }
        if (from < 8) {
          await _datesToUtcDays();
          await _removeSampleFriends();
        }
        await customStatement('PRAGMA user_version = $to');
      });
    },
    beforeOpen: (details) async {
      await customStatement('PRAGMA foreign_keys = ON');
    },
  );

  /// `ALTER TABLE ADD COLUMN`, unless an earlier attempt already added it.
  /// (`createTable` is already `CREATE TABLE IF NOT EXISTS`.)
  Future<void> _addColumnOnce(
    Migrator m,
    TableInfo table,
    GeneratedColumn column,
  ) async {
    final columns = await customSelect(
      'PRAGMA table_info("${table.actualTableName}")',
    ).get();
    if (columns.any((c) => c.read<String>('name') == column.name)) return;
    await m.addColumn(table, column);
  }

  /// Schema 8: date-only values become UTC midnight of their calendar day.
  /// Before, they were the phone's local midnight, which read back a day
  /// early once the phone moved to a zone further west.
  Future<void> _datesToUtcDays() async {
    for (final MapEntry(key: table, value: columns)
        in dateOnlyColumns.entries) {
      for (final column in columns) {
        final rows = await customSelect(
          'SELECT rowid AS id, "$column" AS day FROM "$table" '
          'WHERE "$column" IS NOT NULL',
        ).get();
        for (final row in rows) {
          final stored = row.data['day']!;
          final day = utcDayText(stored);
          if (day == stored) continue;
          await customStatement(
            'UPDATE "$table" SET "$column" = ? WHERE rowid = ?',
            [day, row.read<int>('id')],
          );
        }
      }
    }
  }

  /// A stored date-only value the way schema 8 stores it, like
  /// `2026-09-01T00:00:00.000Z`.
  ///
  /// Before schema 8 a value carries the offset of the zone it was saved in
  /// (`2026-09-01T00:00:00.000 -04:00`), so its calendar day is the one the
  /// phone showed when it was saved: the day the person picked. Anything
  /// else (unix seconds, a UTC time that isn't midnight) is read in this
  /// phone's zone. UTC midnight is left as it is, so converting twice
  /// changes nothing.
  static String utcDayText(Object stored) {
    final DateTime local;
    if (stored is int) {
      local = DateTime.fromMillisecondsSinceEpoch(stored * 1000);
    } else {
      final text = stored as String;
      final saved = _savedWithOffset.firstMatch(text);
      if (saved != null) return '${saved[1]}T00:00:00.000Z';
      if (_utcMidnight.hasMatch(text)) return text;
      local = DateTime.parse(text.endsWith('Z') ? text : '${text}Z').toLocal();
    }
    return DateTime.utc(local.year, local.month, local.day).toIso8601String();
  }

  static final _savedWithOffset = RegExp(
    r'^(\d{4}-\d\d-\d\d)T[\d:.]+ ?[-+]\d\d(?::?\d\d)?$',
  );
  static final _utcMidnight = RegExp(r'^\d{4}-\d\d-\d\dT00:00:00(\.0+)?Z$');

  /// Before schema 8 the demo's sample friends and IOUs stayed behind after
  /// setup, and showed up whenever sign-in was unavailable. Removed for
  /// people who finished setup, if the friends are still exactly the
  /// samples.
  Future<void> _removeSampleFriends() async {
    final setUp = await customSelect(
      "SELECT 1 FROM meta WHERE \"key\" = 'set_up_at'",
    ).get();
    if (setUp.isEmpty) return;
    final friendIds = {
      for (final r in await customSelect('SELECT id FROM friends').get())
        r.read<String>('id'),
    };
    const samples = MockBudgetRepository.sampleFriendIds;
    if (friendIds.length != samples.length || !friendIds.containsAll(samples)) {
      return;
    }
    await customStatement('DELETE FROM friends');
    const splits = MockBudgetRepository.sampleSplitIds;
    await customStatement(
      'DELETE FROM bill_splits WHERE id IN '
      '(${List.filled(splits.length, '?').join(', ')})',
      [...splits],
    );
  }
}

/// The database was last opened by a newer version of Runway than this
/// one. Nothing in it was changed; updating Runway opens it.
class DatabaseTooNewException implements Exception {
  const DatabaseTooNewException(this.version, this.supported);

  /// The file's schema version, and the newest this build reads.
  final int version;
  final int supported;

  @override
  String toString() =>
      'DatabaseTooNewException: the database is version $version, '
      'this build reads up to $supported';
}
