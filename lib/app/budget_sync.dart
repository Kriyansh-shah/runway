/// Budget sync: the whole budget, encrypted on the device with a key made
/// from a passphrase only the person knows, so the server stores data it
/// can't read. Another device signed in to the same account downloads it
/// and unlocks it with the same passphrase.
///
/// It's a snapshot, not a live merge: each save uploads everything, and
/// when two devices both changed, the most recent change wins.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:cryptography/cryptography.dart';
import 'package:flutter/foundation.dart';

/// The encrypted budget as stored on the server, with what's needed to
/// make the key again from the passphrase. None of it reveals the budget.
class EncryptedBudget {
  const EncryptedBudget({
    required this.ciphertext,
    required this.nonce,
    required this.salt,
    required this.iterations,
  });

  /// AES-256-GCM output with its tag, base64.
  final String ciphertext;
  final String nonce;

  /// PBKDF2-HMAC-SHA256 salt (base64) and rounds for the passphrase.
  final String salt;
  final int iterations;
}

/// What the server holds for this account, without downloading the budget.
class RemoteBudgetInfo {
  const RemoteBudgetInfo({
    required this.version,
    required this.updatedAt,
    required this.salt,
  });

  /// Goes up by one with every upload.
  final int version;
  final DateTime updatedAt;

  /// Changes only when the passphrase is changed or sync starts over.
  final String salt;
}

/// The server side. Only the signed-in account can read or write its row.
abstract interface class BudgetBackupStore {
  Future<RemoteBudgetInfo?> info();
  Future<(EncryptedBudget, RemoteBudgetInfo)?> download();

  /// Saves [budget] if the server is still at [expectedVersion] (null: no
  /// copy yet). Returns the new info, or null when another device saved
  /// first.
  Future<RemoteBudgetInfo?> upload(
    EncryptedBudget budget, {
    required int? expectedVersion,
  });

  Future<void> delete();
}

/// What this device remembers about sync, kept in the Keychain / Keystore:
/// the key (so the passphrase is typed once per device), and how far it
/// has synced.
class LocalSyncState {
  const LocalSyncState({
    required this.userId,
    required this.key,
    required this.salt,
    required this.version,
    this.changedAt,
    this.instanceId,
  });

  final String userId;

  /// The derived 256-bit key, base64. Never the passphrase.
  final String key;
  final String salt;

  /// The server version this device last uploaded or downloaded.
  final int version;

  /// When this device last changed the budget without uploading it yet.
  final DateTime? changedAt;

  /// The local budget database this belongs to (see
  /// [BudgetSyncController.instanceId]). Null when saved by a version of
  /// Runway from before it was remembered.
  final String? instanceId;

  bool get dirty => changedAt != null;

  LocalSyncState copyWith({
    int? version,
    DateTime? changedAt,
    bool? clean,
    String? instanceId,
  }) => LocalSyncState(
    userId: userId,
    key: key,
    salt: salt,
    version: version ?? this.version,
    changedAt: clean == true ? null : changedAt ?? this.changedAt,
    instanceId: instanceId ?? this.instanceId,
  );

  Map<String, Object?> toJson() => {
    'userId': userId,
    'key': key,
    'salt': salt,
    'version': version,
    'changedAt': changedAt?.toUtc().toIso8601String(),
    'instanceId': instanceId,
  };

  static LocalSyncState fromJson(Map<String, Object?> json) => LocalSyncState(
    userId: json['userId'] as String,
    key: json['key'] as String,
    salt: json['salt'] as String,
    version: json['version'] as int,
    changedAt: json['changedAt'] == null
        ? null
        : DateTime.parse(json['changedAt'] as String),
    instanceId: json['instanceId'] as String?,
  );
}

abstract interface class LocalSyncStore {
  /// Throws [CorruptSyncStateException] when what's saved can't be read.
  Future<LocalSyncState?> read();
  Future<void> write(LocalSyncState state);
  Future<void> clear();
}

/// Kept in memory only: tests, and platforms without sign-in.
class MemorySyncStore implements LocalSyncStore {
  LocalSyncState? state;

  @override
  Future<LocalSyncState?> read() async => state;

  @override
  Future<void> write(LocalSyncState state) async => this.state = state;

  @override
  Future<void> clear() async => state = null;
}

/// No server: sync is never offered.
class NoBudgetBackups implements BudgetBackupStore {
  const NoBudgetBackups();

  @override
  Future<RemoteBudgetInfo?> info() async => null;

  @override
  Future<(EncryptedBudget, RemoteBudgetInfo)?> download() async => null;

  @override
  Future<RemoteBudgetInfo?> upload(
    EncryptedBudget budget, {
    required int? expectedVersion,
  }) async => null;

  @override
  Future<void> delete() async {}
}

/// The passphrase didn't open the synced budget.
class WrongPassphraseException implements Exception {
  const WrongPassphraseException();
}

/// Sync failed for a reason worth telling the person.
class SyncException implements Exception {
  const SyncException(this.message);
  final String message;

  /// The synced copy was saved by a newer version of Runway.
  static const updateNeeded = SyncException(
    'Update Runway to keep syncing. Your budget was synced from a newer '
    'version.',
  );

  /// The synced copy is damaged.
  static const unreadable = SyncException(
    'Couldn\'t read the synced copy. To replace it with this device\'s '
    'budget, turn sync off on every device, then on again.',
  );

  @override
  String toString() => message;
}

/// What this device saved about sync is damaged. It's forgotten, and the
/// passphrase is asked for again.
class CorruptSyncStateException implements Exception {
  const CorruptSyncStateException(this.cause);
  final Object cause;

  @override
  String toString() => 'Saved sync state unreadable: $cause';
}

/// Sync was forgotten (signed out, erased) while a task was running: the
/// task stops without saving anything.
class _Forgotten implements Exception {
  const _Forgotten();
}

/// PBKDF2 to turn the passphrase into a key, AES-256-GCM to seal the
/// budget. The account ID is bound in as associated data, so a copy can't
/// be moved to someone else's account and opened there.
class BudgetCipher {
  const BudgetCipher({this.iterations = defaultIterations});

  /// OWASP's 2023 advice for PBKDF2-HMAC-SHA256.
  static const defaultIterations = 600000;

  final int iterations;

  static final _aes = AesGcm.with256bits();

  static String newSalt() {
    final random = math.Random.secure();
    return base64Encode(List.generate(16, (_) => random.nextInt(256)));
  }

  Future<String> deriveKey(String passphrase, String salt) async {
    final pbkdf2 = Pbkdf2(
      macAlgorithm: Hmac.sha256(),
      iterations: iterations,
      bits: 256,
    );
    final key = await pbkdf2.deriveKeyFromPassword(
      password: passphrase,
      nonce: base64Decode(salt),
    );
    return base64Encode(await key.extractBytes());
  }

  Future<EncryptedBudget> seal(
    Map<String, Object?> snapshot, {
    required String key,
    required String salt,
    required String userId,
  }) async {
    final box = await _aes.encrypt(
      utf8.encode(jsonEncode(snapshot)),
      secretKey: SecretKey(base64Decode(key)),
      aad: utf8.encode(userId),
    );
    return EncryptedBudget(
      ciphertext: base64Encode([...box.cipherText, ...box.mac.bytes]),
      nonce: base64Encode(box.nonce),
      salt: salt,
      iterations: iterations,
    );
  }

  /// Throws [WrongPassphraseException] when [key] doesn't fit, and
  /// [SyncException.unreadable] when the copy isn't one at all.
  Future<Map<String, Object?>> open(
    EncryptedBudget budget, {
    required String key,
    required String userId,
  }) async {
    final List<int> bytes;
    final List<int> nonce;
    try {
      bytes = base64Decode(budget.ciphertext);
      nonce = base64Decode(budget.nonce);
    } on FormatException {
      throw SyncException.unreadable;
    }
    if (bytes.length < 16) throw const WrongPassphraseException();
    final List<int> plain;
    try {
      plain = await _aes.decrypt(
        SecretBox(
          bytes.sublist(0, bytes.length - 16),
          nonce: nonce,
          mac: Mac(bytes.sublist(bytes.length - 16)),
        ),
        secretKey: SecretKey(base64Decode(key)),
        aad: utf8.encode(userId),
      );
    } on SecretBoxAuthenticationError {
      throw const WrongPassphraseException();
    } on ArgumentError {
      // A nonce of the wrong length.
      throw SyncException.unreadable;
    }
    try {
      return (jsonDecode(utf8.decode(plain)) as Map).cast<String, Object?>();
    } on Object {
      throw SyncException.unreadable;
    }
  }
}

enum SyncStatus {
  /// Not signed in, or sync never turned on for this account.
  off,

  /// The account has a synced budget this device can't open yet.
  needsPassphrase,

  /// On and up to date (or about to upload a change).
  on,
}

/// Error message for a new passphrase, or null when it's fine. Only new
/// passphrases are checked; one chosen under the old 8-character rule
/// still opens its synced copy.
///
/// The synced copy can only be attacked by guessing the passphrase
/// offline (if the server's database ever leaked), so length is what
/// matters: 12+ characters, and not one or two characters repeated.
String? validatePassphrase(String passphrase) {
  if (passphrase.length < 12) {
    return 'Use at least 12 characters. A few random words work well, like '
        '"purple taco river lamp".';
  }
  if (passphrase.length > 200) return 'That\'s too long.';
  if (passphrase.toLowerCase().split('').toSet().length < 5) {
    return 'That\'s too easy to guess. Try a few random words.';
  }
  return null;
}

/// The app schema a snapshot was saved with (0 when it doesn't say).
int _schemaOf(Map<String, Object?> snapshot) =>
    snapshot['schema'] is int ? snapshot['schema'] as int : 0;

/// Runs sync for one device: uploads after local changes (a few seconds
/// later, so a burst of edits is one upload), downloads newer copies, and
/// settles the case where both changed by keeping the most recent.
class BudgetSyncController extends ChangeNotifier {
  BudgetSyncController({
    required this.store,
    required this.local,
    required this.exportBudget,
    required this.importBudget,
    required this.userId,
    this.instanceId,
    this.needsSetup,
    this.cipher = const BudgetCipher(),
    this.uploadDelay = const Duration(seconds: 4),
    DateTime Function()? clock,
  }) : _clock = clock ?? DateTime.now;

  final BudgetBackupStore store;
  final LocalSyncStore local;
  final BudgetCipher cipher;
  final Future<Map<String, Object?>> Function() exportBudget;

  /// Replaces this device's budget with [snapshot], unless `stale()` says
  /// it changed here since sync looked (checked once pending saves are
  /// done). Returns whether it replaced it.
  final Future<bool> Function(
    Map<String, Object?> snapshot,
    bool Function() stale,
  )
  importBudget;

  /// The signed-in account, or null.
  final String? Function() userId;

  /// A random ID for this device's budget database, made with it. Sync's
  /// saved state (in the Keychain, which can outlive a deleted app) only
  /// counts for the database it was saved with. Null: not checked.
  final Future<String> Function()? instanceId;

  /// Whether this device's budget is still waiting for setup.
  final bool Function()? needsSetup;
  final Duration uploadDelay;
  final DateTime Function() _clock;

  SyncStatus _status = SyncStatus.off;
  DateTime? _lastSynced;
  String? _error;
  bool _busy = false;
  Timer? _pending;
  Future<void> _queue = Future.value();
  bool _disposed = false;

  /// Counts local changes, so a check can tell whether one happened while
  /// it was downloading.
  int _edits = 0;

  /// Goes up when sync is forgotten; tasks started before then stop.
  int _generation = 0;
  int _taskGeneration = 0;

  /// Shown through [error] after a sync that worked but had to drop one
  /// side's changes.
  String? _notice;

  SyncStatus get status => _status;

  /// When this device last matched the synced copy.
  DateTime? get lastSynced => _lastSynced;

  /// Why the last sync didn't work, if it didn't (or what it had to
  /// replace). Cleared on the next sync that works.
  String? get error => _error;
  bool get busy => _busy;

  /// Runs [task] after any sync work already going, one at a time.
  Future<void> _serial(Future<void> Function() task) {
    final result = _queue.then((_) {
      _taskGeneration = _generation;
      return task();
    });
    _queue = result.then<void>((_) {}, onError: (_) {});
    return result;
  }

  /// Stops the running task if sync was forgotten since it started.
  void _stillCurrent() {
    if (_taskGeneration != _generation) throw const _Forgotten();
  }

  Future<void> _run(Future<void> Function() task) => _serial(() async {
    _busy = true;
    _notify();
    try {
      await task();
      _error = _notice;
    } on Object catch (e) {
      if (e is _Forgotten || _taskGeneration != _generation) {
        // Signed out or erased meanwhile: nothing left to report.
        return;
      }
      if (e is WrongPassphraseException) rethrow;
      if (e is SyncException) {
        _error = e.message;
        rethrow;
      }
      debugPrint('Budget sync failed: $e');
      _error = 'Couldn\'t sync. Check your connection; it\'ll try again.';
      throw SyncException(_error!);
    } finally {
      _notice = null;
      _busy = false;
      _notify();
    }
  });

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  /// The saved state, or null when there's none. A damaged one is cleared,
  /// so the passphrase is asked for again instead of failing forever.
  Future<LocalSyncState?> _readState() async {
    try {
      return await local.read();
    } on CorruptSyncStateException catch (e) {
      debugPrint('$e');
      await local.clear();
      return null;
    }
  }

  Future<void> _save(LocalSyncState state) async {
    _stillCurrent();
    await local.write(state);
  }

  /// Brings this device and the synced copy together. Safe to call any
  /// time (launch, sign-in, coming back to the app); errors end up in
  /// [error].
  Future<void> check() async {
    try {
      await _run(_check);
    } on Object {
      // Shown through [error].
    }
  }

  Future<void> _check() async {
    final edits = _edits;
    final user = userId();
    var state = await _readState();
    if (user == null) {
      _status = SyncStatus.off;
      return;
    }
    if (state != null && state.userId != user) {
      await local.clear();
      state = null;
    }
    if (state != null) state = await _belongsHere(state);
    final remote = await store.info();
    _stillCurrent();
    if (state == null) {
      _status = remote == null ? SyncStatus.off : SyncStatus.needsPassphrase;
      return;
    }
    if (remote == null) {
      // Another device turned sync off and deleted the copy.
      await local.clear();
      _status = SyncStatus.off;
      return;
    }
    if (remote.salt != state.salt) {
      // The passphrase was changed (or sync started over) elsewhere.
      await local.clear();
      _status = SyncStatus.needsPassphrase;
      return;
    }
    _status = SyncStatus.on;
    if (remote.version != state.version) {
      await _catchUp(state, edits);
    } else if (state.dirty) {
      // The copy is the one this device last saw, so it's from a schema
      // this version can write over.
      await _upload(state, expectedVersion: state.version);
    }
    _stillCurrent();
    _lastSynced = _clock();
  }

  /// [state], if it was saved for this device's budget database; null
  /// (and forgotten) if not.
  ///
  /// The Keychain can outlive a deleted app while the database doesn't:
  /// after a reinstall the saved state describes a budget that's gone, and
  /// trusting it would upload the empty new one over the synced copy. So
  /// such a device starts over like a new one, and offers to unlock.
  Future<LocalSyncState?> _belongsHere(LocalSyncState state) async {
    final idOf = instanceId;
    if (idOf == null) return state;
    if (needsSetup?.call() ?? false) {
      // A budget that was never set up isn't one sync saved anything for.
      await local.clear();
      return null;
    }
    final here = await idOf();
    if (state.instanceId == here) return state;
    if (state.instanceId == null) {
      // Saved before Runway remembered the database; this set-up budget
      // is the one it was syncing.
      final adopted = state.copyWith(instanceId: here);
      await _save(adopted);
      return adopted;
    }
    await local.clear();
    return null;
  }

  /// The synced copy moved on since this device last saw it: bring it here,
  /// or, if this device changed more recently, upload over it.
  Future<void> _catchUp(LocalSyncState state, int edits) async {
    final found = await store.download();
    _stillCurrent();
    if (found == null) return;
    final (budget, info) = found;
    final snapshot = await cipher.open(
      budget,
      key: state.key,
      userId: state.userId,
    );
    final mineIsNewer = state.dirty && state.changedAt!.isAfter(info.updatedAt);
    if (mineIsNewer) {
      _notice =
          'Changes from another device were replaced by newer ones made '
          'here.';
      return _upload(
        state,
        expectedVersion: info.version,
        remoteSchema: _schemaOf(snapshot),
      );
    }
    final replaced = await _import(snapshot, edits: edits);
    _stillCurrent();
    if (!replaced) {
      // Changed here while the copy was downloading: those edits are now
      // the most recent change, so they're kept and uploaded instead of
      // being wiped by the import.
      final now = state.copyWith(changedAt: _clock());
      await _save(now);
      _notice =
          'Changes from another device were replaced by newer ones made '
          'here.';
      return _upload(
        now,
        expectedVersion: info.version,
        remoteSchema: _schemaOf(snapshot),
      );
    }
    if (state.dirty) {
      // Both changed and the other device's change is newer. Most recent
      // wins; say so rather than dropping this device's edits silently.
      _notice =
          'Newer changes from another device replaced edits made here '
          'while offline.';
    }
    await _save(state.copyWith(version: info.version, clean: true));
  }

  /// Hands [snapshot] to [importBudget]. With [edits], it's skipped if
  /// this device changed since [_edits] was that.
  Future<bool> _import(Map<String, Object?> snapshot, {int? edits}) async {
    try {
      return await importBudget(
        snapshot,
        () =>
            (edits != null && _edits != edits) ||
            _taskGeneration != _generation,
      );
    } on SyncException {
      rethrow;
    } on Object catch (e) {
      debugPrint('Synced copy not imported: $e');
      throw SyncException.unreadable;
    }
  }

  /// Uploads this device's budget. With [remoteSchema], the copy it
  /// replaces was saved with that schema: a newer one than this version
  /// knows is never written over, since an older snapshot would wipe
  /// what's in the newer tables for every device.
  Future<void> _upload(
    LocalSyncState state, {
    required int? expectedVersion,
    int? remoteSchema,
  }) async {
    final startedAt = _clock();
    final snapshot = await exportBudget();
    if (remoteSchema != null && remoteSchema > _schemaOf(snapshot)) {
      throw SyncException.updateNeeded;
    }
    final sealed = await cipher.seal(
      snapshot,
      key: state.key,
      salt: state.salt,
      userId: state.userId,
    );
    final info = await store.upload(sealed, expectedVersion: expectedVersion);
    _stillCurrent();
    if (info == null) {
      // Another device saved in between: start over from the top.
      return _check();
    }
    final now = await _readState() ?? state;
    final changedSince =
        now.changedAt != null && now.changedAt!.isAfter(startedAt);
    await _save(now.copyWith(version: info.version, clean: !changedSince));
  }

  /// Turns sync on with a new [passphrase] when the account has no synced
  /// copy yet, uploading this device's budget.
  Future<void> turnOn(String passphrase) => _run(() async {
    final user = _requireUser();
    final salt = BudgetCipher.newSalt();
    final key = await cipher.deriveKey(passphrase, salt);
    final state = LocalSyncState(
      userId: user,
      key: key,
      salt: salt,
      version: 0,
      changedAt: _clock(),
      instanceId: await instanceId?.call(),
    );
    await _save(state);
    _status = SyncStatus.on;
    await _upload(state, expectedVersion: null);
    _lastSynced = _clock();
  });

  /// Opens the account's synced copy with [passphrase] and replaces this
  /// device's budget with it. Throws [WrongPassphraseException].
  Future<void> unlock(String passphrase) => _run(() async {
    final user = _requireUser();
    final remote = await store.info();
    if (remote == null) {
      throw const SyncException('There\'s no synced budget to bring here.');
    }
    final key = await cipher.deriveKey(passphrase, remote.salt);
    final found = await store.download();
    if (found == null) {
      throw const SyncException('There\'s no synced budget to bring here.');
    }
    final (budget, info) = found;
    final snapshot = await cipher.open(budget, key: key, userId: user);
    _stillCurrent();
    // Asked for, so it replaces this device's budget whatever changed
    // here; only a save still in flight can hold it up.
    if (!await _import(snapshot)) {
      throw const SyncException('Your budget was still saving. Try again.');
    }
    await _save(
      LocalSyncState(
        userId: user,
        key: key,
        salt: remote.salt,
        version: info.version,
        instanceId: await instanceId?.call(),
      ),
    );
    _status = SyncStatus.on;
    _lastSynced = _clock();
  });

  /// For a forgotten passphrase: deletes the synced copy and syncs this
  /// device's budget again under a new [passphrase].
  Future<void> startOver(String passphrase) async {
    await _run(() async {
      _requireUser();
      await store.delete();
      await local.clear();
    });
    await turnOn(passphrase);
  }

  /// Stops syncing on this device. With [deleteCopy], the synced copy is
  /// deleted too, which stops sync on every device.
  Future<void> turnOff({required bool deleteCopy}) => _run(() async {
    _pending?.cancel();
    if (deleteCopy) await store.delete();
    await local.clear();
    _status = deleteCopy ? SyncStatus.off : SyncStatus.needsPassphrase;
  });

  /// This device's budget changed: upload it shortly.
  ///
  /// The change is recorded whenever this device has sync set up, even
  /// before a check has reached the server (offline, or still starting),
  /// so a synced copy that's older can't wipe it later.
  void localChanged() {
    _edits++;
    final at = _clock();
    final user = userId();
    if (user == null) return;
    unawaited(
      _serial(() async {
        final state = await _readState();
        // The latest change time, so "most recent wins" compares the
        // right moment.
        if (state != null && state.userId == user) {
          await _save(state.copyWith(changedAt: at));
        }
      }).catchError((Object _) {}),
    );
    if (_status != SyncStatus.on) return;
    _pending?.cancel();
    _pending = Timer(uploadDelay, () => unawaited(check()));
  }

  /// Uploads a change now instead of after [uploadDelay]: one waiting for
  /// the timer, or one recorded while sync couldn't reach the server.
  /// Does nothing when there's nothing to upload.
  Future<void> flush() async {
    final pending = _pending;
    _pending = null;
    final waiting = pending != null && pending.isActive;
    pending?.cancel();
    if (!waiting) {
      if (userId() == null) return;
      // In line, so a change being recorded right now counts.
      var dirty = false;
      await _serial(() async {
        dirty = (await _readState())?.dirty ?? false;
      }).catchError((Object _) {});
      if (!dirty) return;
    }
    await check();
  }

  /// Forgets sync on this device (signed out or erased) straight away, even
  /// if a sync is stuck waiting on the network; that one stops without
  /// saving anything. The synced copy stays for the next sign-in.
  Future<void> forget() async {
    _generation++;
    _pending?.cancel();
    _status = SyncStatus.off;
    _lastSynced = null;
    _error = null;
    _notify();
    await local.clear();
  }

  String _requireUser() {
    final user = userId();
    if (user == null) throw const SyncException('Sign in to sync.');
    return user;
  }

  @override
  void dispose() {
    _disposed = true;
    _pending?.cancel();
    super.dispose();
  }
}
