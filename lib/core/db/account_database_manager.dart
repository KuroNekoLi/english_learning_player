import 'dart:async';

import '../account/account_scope.dart';
import 'local_database.dart';

/// Owns the active profile's DB for the lifetime of a provider container.
/// Serializes open/close and rejects stale selections; UI subscriptions do not
/// own the database. All application repositories borrow this same handle.
final class AccountDatabaseManager {
  AccountDatabaseManager(this._open);

  final Future<LocalDatabase> Function(AccountScope) _open;
  Future<void> _tail = Future.value();
  LocalDatabase? _database;
  String? _activeKey;
  String? _requestedKey;
  Future<LocalDatabase>? _pending;
  int _generation = 0;
  bool _disposed = false;
  bool _closeFailed = false;
  final _resettingKeys = <String>{};

  Future<T> _serialize<T>(Future<T> Function() action) {
    final result = _tail.then((_) => action());
    _tail = result.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    return result;
  }

  Future<LocalDatabase> select(AccountScope scope) {
    if (_disposed) return Future.error(StateError('Database manager closed.'));
    final key = scope.storageKey;
    if (_resettingKeys.contains(key)) {
      return Future.error(StateError('Local data reset in progress.'));
    }
    if (_requestedKey == key && _pending != null) return _pending!;
    _requestedKey = key;
    final generation = ++_generation;
    bool current() => !_disposed && generation == _generation;
    final operation = _serialize(() async {
      if (!current()) throw StateError('Database selection superseded.');
      if (_activeKey != key || _closeFailed) await _closeActive();
      if (!current()) throw StateError('Database selection superseded.');
      final database = _database ?? await _open(scope);
      _database = database;
      _activeKey = key;
      if (!current()) {
        // The next serialized selection/disposal owns cleanup.
        throw StateError('Database selection superseded.');
      }
      return database;
    });
    late final Future<LocalDatabase> pending;
    pending = operation.whenComplete(() {
      if (identical(_pending, pending)) _pending = null;
    });
    return _pending = pending;
  }

  Future<void> _closeActive() async {
    final database = _database;
    if (database == null) return;
    _closeFailed = true;
    await database.close();
    _database = null;
    _activeKey = null;
    _closeFailed = false;
  }

  /// Serializes profile deletion with all database selections. The caller
  /// must stop account work and leave the profile before requesting deletion.
  Future<void> purge(
    AccountScope scope,
    Future<void> Function(AccountScope) delete,
  ) {
    final key = scope.storageKey;
    if (_disposed || !_resettingKeys.add(key)) {
      return Future.error(StateError('Local data reset unavailable.'));
    }
    if (_requestedKey == key) {
      ++_generation;
      _requestedKey = null;
      _pending = null;
    }
    return _serialize(() async {
      if (_activeKey == key) await _closeActive();
      await delete(scope);
    }).whenComplete(() => _resettingKeys.remove(key));
  }

  Future<void> dispose() {
    _disposed = true;
    ++_generation;
    return _serialize(_closeActive);
  }
}
