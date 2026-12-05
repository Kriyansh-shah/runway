import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:runway/app/budget_sync.dart';

import 'fake_budget_server.dart';

/// A device: its budget is just a map here.
class Device {
  Device(this.server, {this.user = 'u1', MemorySyncStore? keychain})
    : keychain = keychain ?? MemorySyncStore() {
    sync = BudgetSyncController(
      store: server,
      local: this.keychain,
      exportBudget: () async => {...budget},
      importBudget: (s, stale) async {
        await beforeImport?.call();
        if (stale()) return false;
        if ((s['schema'] as int? ?? 0) > schema) {
          throw SyncException.updateNeeded;
        }
        budget = {...s};
        return true;
      },
      userId: () => user,
      instanceId: () async => database,
      needsSetup: () => needsSetup,
      cipher: const BudgetCipher(iterations: 1000),
      uploadDelay: Duration.zero,
      clock: () => now,
    );
  }

  static var _databases = 0;

  final FakeServer server;

  /// The Keychain: shared with a [Device] made for a reinstall.
  final MemorySyncStore keychain;
  String? user;
  Map<String, Object?> budget = {'expenses': <Object?>[]};
  DateTime now = DateTime.utc(2026, 10, 20, 12);
  late final BudgetSyncController sync;

  /// The local database's sync instance ID; new for a fresh database.
  String database = 'db-${_databases++}';
  bool needsSetup = false;

  /// The newest schema this device's app knows.
  int schema = 7;

  /// Runs just before a downloaded copy replaces the budget.
  Future<void> Function()? beforeImport;

  /// Changes the budget and lets the upload happen.
  Future<void> spend(String what) async {
    edit(what);
    await sync.flush();
  }

  /// Changes the budget, as a save would, without waiting for sync.
  void edit(String what) {
    budget = {
      ...budget,
      'expenses': [...(budget['expenses'] as List), what],
    };
    sync.localChanged();
  }
}

/// A Keychain whose saved sync state is damaged until it's cleared.
class _CorruptStore extends MemorySyncStore {
  bool corrupt = true;

  @override
  Future<LocalSyncState?> read() async {
    if (corrupt) throw const CorruptSyncStateException('bad json');
    return super.read();
  }

  @override
  Future<void> clear() async {
    corrupt = false;
    await super.clear();
  }
}

void main() {
  late FakeServer server;
  setUp(() => server = FakeServer());

  test('the server only ever gets ciphertext', () async {
    final phone = Device(server)..budget = {'note': 'Rent \$900'};
    await phone.sync.turnOn('correct horse');

    expect(server.budget!.ciphertext, isNot(contains('Rent')));
    expect(server.budget!.ciphertext, isNot(contains('900')));
    expect(phone.sync.status, SyncStatus.on);
  });

  test('a new device unlocks the budget with the passphrase', () async {
    final phone = Device(server);
    await phone.spend('coffee');
    await phone.sync.turnOn('correct horse');

    final web = Device(server);
    await web.sync.check();
    expect(web.sync.status, SyncStatus.needsPassphrase);

    await expectLater(
      web.sync.unlock('wrong horse'),
      throwsA(isA<WrongPassphraseException>()),
    );
    expect(web.budget['expenses'], isEmpty);

    await web.sync.unlock('correct horse');
    expect(web.budget['expenses'], ['coffee']);
    expect(web.sync.status, SyncStatus.on);
  });

  test('changes flow both ways', () async {
    final phone = Device(server);
    await phone.sync.turnOn('correct horse');
    final web = Device(server);
    await web.sync.unlock('correct horse');

    await phone.spend('lunch');
    await web.sync.check();
    expect(web.budget['expenses'], ['lunch']);

    web.now = web.now.add(const Duration(minutes: 1));
    await web.spend('books');
    await phone.sync.check();
    expect(phone.budget['expenses'], ['lunch', 'books']);
  });

  test('when both changed, the most recent change wins', () async {
    final phone = Device(server);
    await phone.sync.turnOn('correct horse');
    final web = Device(server);
    await web.sync.unlock('correct horse');

    // The web goes offline, changes something, then the phone changes
    // something later and uploads.
    server.offline = true;
    await web.spend('older');
    server.offline = false;
    phone.now = web.now.add(const Duration(minutes: 5));
    server.clock = () => phone.now;
    await phone.spend('newer');

    await web.sync.check();
    expect(web.budget['expenses'], ['newer']);
  });

  test('a copy from another account can\'t be opened', () async {
    final phone = Device(server);
    await phone.sync.turnOn('correct horse');
    final stranger = Device(server, user: 'u2');
    await expectLater(
      stranger.sync.unlock('correct horse'),
      throwsA(isA<WrongPassphraseException>()),
    );
  });

  test('offline: the error shows and the change uploads later', () async {
    final phone = Device(server);
    await phone.sync.turnOn('correct horse');
    server.offline = true;
    await phone.spend('taxi');
    expect(phone.sync.error, isNotNull);

    server.offline = false;
    await phone.sync.check();
    expect(phone.sync.error, isNull);
    final web = Device(server);
    await web.sync.unlock('correct horse');
    expect(web.budget['expenses'], ['taxi']);
  });

  test('starting over replaces the copy and locks out the old key', () async {
    final phone = Device(server);
    await phone.sync.turnOn('forgotten');
    final web = Device(server);
    await web.sync.unlock('forgotten');

    phone.budget = {
      'expenses': ['fresh'],
    };
    await phone.sync.startOver('remembered');
    await web.sync.check();
    expect(web.sync.status, SyncStatus.needsPassphrase);
    await web.sync.unlock('remembered');
    expect(web.budget['expenses'], ['fresh']);
  });

  test('deleting the copy turns sync off everywhere', () async {
    final phone = Device(server);
    await phone.sync.turnOn('correct horse');
    final web = Device(server);
    await web.sync.unlock('correct horse');

    await phone.sync.turnOff(deleteCopy: true);
    await web.sync.check();
    expect(server.row, isNull);
    expect(web.sync.status, SyncStatus.off);
  });

  group('reinstalling', () {
    test('a fresh database never uploads over the synced budget', () async {
      final phone = Device(server);
      await phone.spend('coffee');
      await phone.sync.turnOn('correct horse');

      // Deleted and reinstalled: the Keychain survives, the database is
      // new and waits for setup.
      final again = Device(server, keychain: phone.keychain)..needsSetup = true;
      await again.sync.check();
      expect(again.sync.status, SyncStatus.needsPassphrase);
      expect(again.keychain.state, isNull);

      // Setting up an empty budget doesn't touch the synced one...
      again.needsSetup = false;
      await again.spend('first');
      expect(server.row!.version, 1);

      // ...which unlocks as it was.
      await again.sync.unlock('correct horse');
      expect(again.budget['expenses'], ['coffee']);
      expect(again.keychain.state!.instanceId, again.database);
    });

    test('a different database, even set up, starts over', () async {
      final phone = Device(server);
      await phone.sync.turnOn('correct horse');
      final again = Device(server, keychain: phone.keychain);
      await again.spend('stray');
      await again.sync.check();
      expect(again.sync.status, SyncStatus.needsPassphrase);
      expect(server.row!.version, 1);
    });

    test('a state saved before instance IDs adopts a set-up budget', () async {
      final phone = Device(server);
      await phone.sync.turnOn('correct horse');
      final saved = phone.keychain.state!;
      phone.keychain.state = LocalSyncState(
        userId: saved.userId,
        key: saved.key,
        salt: saved.salt,
        version: saved.version,
      );
      await phone.spend('lunch');
      expect(phone.sync.status, SyncStatus.on);
      expect(phone.keychain.state!.instanceId, phone.database);
      expect(server.row!.version, 2);
    });

    test('a state saved before instance IDs, budget not set up', () async {
      final phone = Device(server);
      await phone.sync.turnOn('correct horse');
      final saved = phone.keychain.state!;
      final again = Device(server, keychain: phone.keychain)..needsSetup = true;
      again.keychain.state = LocalSyncState(
        userId: saved.userId,
        key: saved.key,
        salt: saved.salt,
        version: saved.version,
      );
      await again.sync.check();
      expect(again.sync.status, SyncStatus.needsPassphrase);
      expect(server.row!.version, 1);
    });
  });

  test('edits made offline at launch upload once online', () async {
    final phone = Device(server);
    await phone.sync.turnOn('correct horse');

    // Relaunched offline: the check never reaches the server.
    final relaunched = Device(server, keychain: phone.keychain)
      ..database = phone.database
      ..budget = phone.budget;
    server.offline = true;
    await relaunched.sync.check();
    expect(relaunched.sync.status, SyncStatus.off);
    await relaunched.spend('taxi');
    expect(relaunched.keychain.state!.dirty, isTrue);

    server.offline = false;
    relaunched.now = relaunched.now.add(const Duration(minutes: 1));
    server.clock = () => relaunched.now;
    await relaunched.sync.check();
    final web = Device(server);
    await web.sync.unlock('correct horse');
    expect(web.budget['expenses'], ['taxi']);
  });

  test('a newer copy replacing offline edits says so', () async {
    final phone = Device(server);
    await phone.sync.turnOn('correct horse');
    final web = Device(server);
    await web.sync.unlock('correct horse');

    server.offline = true;
    await phone.spend('older');
    server.offline = false;
    web.now = phone.now.add(const Duration(minutes: 5));
    server.clock = () => web.now;
    await web.spend('newer');

    await phone.sync.check();
    expect(phone.budget['expenses'], ['newer']);
    expect(phone.sync.error, contains('replaced edits made here'));
    await phone.sync.check();
    expect(phone.sync.error, isNull);
  });

  test('an edit made while downloading isn\'t wiped by the import', () async {
    final phone = Device(server);
    await phone.sync.turnOn('correct horse');
    final web = Device(server);
    await web.sync.unlock('correct horse');
    await web.spend('lunch');

    phone.beforeImport = () async => phone.edit('coffee');
    phone.now = phone.now.add(const Duration(minutes: 1));
    server.clock = () => phone.now;
    await phone.sync.check();
    phone.beforeImport = null;

    expect(phone.budget['expenses'], ['coffee']);
    await web.sync.check();
    expect(web.budget['expenses'], ['coffee']);
  });

  test('forgetting doesn\'t wait for a request that hangs', () async {
    final phone = Device(server);
    await phone.sync.turnOn('correct horse');
    server.stall = Completer<void>();
    final checking = phone.sync.check();
    await Future<void>.delayed(Duration.zero); // now waiting on the server

    await phone.sync.forget();
    expect(phone.keychain.state, isNull);
    expect(phone.sync.status, SyncStatus.off);

    // The stuck check finishing later saves nothing.
    server.stall!.complete();
    server.stall = null;
    await checking;
    expect(phone.keychain.state, isNull);
    expect(phone.sync.status, SyncStatus.off);
    expect(phone.sync.error, isNull);
  });

  group('a copy from a newer version of Runway', () {
    late Device phone;
    late Device web;

    setUp(() async {
      phone = Device(server)..budget = {'schema': 7, 'expenses': <Object?>[]};
      await phone.sync.turnOn('correct horse');
      web = Device(server)..schema = 8;
      await web.sync.unlock('correct horse');
      web.budget = {
        'schema': 8,
        'expenses': ['new'],
      };
      web.now = phone.now.add(const Duration(minutes: 1));
      server.clock = () => web.now;
      await web.spend('newer');
    });

    test('asks for an update instead of blaming the connection', () async {
      await phone.sync.check();
      expect(phone.sync.error, SyncException.updateNeeded.message);
      expect(phone.budget['schema'], 7);
    });

    test('is never written over, even with newer edits here', () async {
      server.offline = true;
      phone.now = web.now.add(const Duration(minutes: 5));
      await phone.spend('old app');
      server.offline = false;
      await phone.sync.check();
      expect(phone.sync.error, SyncException.updateNeeded.message);
      expect(server.row!.version, 2);
    });
  });

  test('a damaged synced copy says so', () async {
    final phone = Device(server);
    await phone.sync.turnOn('correct horse');
    server.budget = const EncryptedBudget(
      ciphertext: 'not base64!',
      nonce: 'x',
      salt: 'x',
      iterations: 1000,
    );
    server.row = RemoteBudgetInfo(
      version: 2,
      updatedAt: phone.now,
      salt: server.row!.salt,
    );
    await phone.sync.check();
    expect(phone.sync.error, SyncException.unreadable.message);
  });

  test('a damaged saved state asks for the passphrase again', () async {
    final phone = Device(server);
    await phone.sync.turnOn('correct horse');
    final keychain = _CorruptStore()..state = phone.keychain.state;
    final again = Device(server, keychain: keychain)..database = phone.database;
    await again.sync.check();
    expect(again.sync.status, SyncStatus.needsPassphrase);
    expect(keychain.state, isNull);
  });

  test('signed out: sync is off', () async {
    final phone = Device(server)..user = null;
    await phone.sync.check();
    expect(phone.sync.status, SyncStatus.off);
  });

  test('new passphrases need 12 characters and some variety', () {
    expect(validatePassphrase('short'), isNotNull);
    expect(validatePassphrase('elevenchars'), isNotNull); // 11
    expect(validatePassphrase('aaaaaaaaaaaaaaaa'), isNotNull);
    expect(validatePassphrase('121212121212'), isNotNull);
    expect(validatePassphrase('correct horse'), isNull);
    expect(validatePassphrase('purple taco river lamp'), isNull);
    expect(validatePassphrase('x' * 201), isNotNull);
  });
}
