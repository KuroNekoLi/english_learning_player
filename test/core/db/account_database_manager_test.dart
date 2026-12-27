import 'dart:async';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:english_learning_player/core/db/account_database_manager.dart';
import 'package:english_learning_player/core/db/account_database_service.dart';
import 'package:english_learning_player/core/db/account_database_opener.dart';
import 'package:english_learning_player/core/db/account_database_providers.dart';
import 'package:english_learning_player/core/account/account_scope_providers.dart';
import 'package:english_learning_player/core/db/local_database.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

class _TrackedDb extends LocalDatabase {
  _TrackedDb(this.events, this.label) : super(NativeDatabase.memory());
  final List<String> events;
  final String label;
  Completer<void>? closeGate;
  bool failClose = false;
  @override
  Future<void> close() async {
    events.add('close:$label');
    await closeGate?.future;
    if (failClose) throw StateError('close failed');
    await super.close();
    events.add('closed:$label');
  }
}

class _Opener implements AccountDatabaseOpener {
  final events = <String>[];
  final opened = <_TrackedDb>[];
  Completer<void>? openGate;
  bool failOpen = false;
  @override
  Future<LocalDatabase> openDatabase(AccountScope scope) async {
    events.add('open:${scope.ownerId}');
    await openGate?.future;
    if (failOpen) throw StateError('open failed');
    final db = _TrackedDb(events, scope.ownerId);
    opened.add(db);
    return db;
  }
}

void main() {
  final a = AccountScope('a');
  final b = AccountScope('b');
  test(
    'concurrent same profile and new scope object reuse one instance',
    () async {
      final opener = _Opener();
      final manager = AccountDatabaseManager(opener.openDatabase);
      final one = manager.select(a);
      final two = manager.select(AccountScope('a'));
      expect(identical(one, two), isTrue);
      final db = await one;
      expect(await two, same(db));
      expect(await manager.select(a), same(db));
      expect(opener.opened, hasLength(1));
      await manager.dispose();
      expect(opener.events, ['open:a', 'close:a', 'closed:a']);
    },
  );
  test(
    'switch waits for previous DB close and rejects stale selection',
    () async {
      final opener = _Opener();
      final manager = AccountDatabaseManager(opener.openDatabase);
      final db = await manager.select(a) as _TrackedDb;
      db.closeGate = Completer<void>();
      final next = manager.select(b);
      final stale = expectLater(next, throwsStateError);
      await Future<void>.delayed(Duration.zero);
      expect(opener.events, ['open:a', 'close:a']);
      final again = manager.select(a);
      db.closeGate!.complete();
      await stale;
      expect(await again, isNot(same(db)));
      expect(opener.events, ['open:a', 'close:a', 'closed:a', 'open:a']);
      await manager.dispose();
    },
  );
  test('dispose during opening rejects stale handle and closes it', () async {
    final opener = _Opener()..openGate = Completer<void>();
    final manager = AccountDatabaseManager(opener.openDatabase);
    final pending = expectLater(manager.select(a), throwsStateError);
    await Future<void>.delayed(Duration.zero);
    final closing = manager.dispose();
    opener.openGate!.complete();
    await pending;
    await closing;
    expect(opener.events, ['open:a', 'close:a', 'closed:a']);
    await expectLater(manager.select(b), throwsStateError);
  });
  test(
    'open and close errors do not poison queue or overlap handles',
    () async {
      final opener = _Opener()..failOpen = true;
      final manager = AccountDatabaseManager(opener.openDatabase);
      await expectLater(manager.select(a), throwsStateError);
      opener.failOpen = false;
      final db = await manager.select(a) as _TrackedDb;
      db.failClose = true;
      await expectLater(manager.select(b), throwsStateError);
      expect(opener.opened, hasLength(1));
      db.failClose = false;
      await manager.select(b);
      expect(opener.events, [
        'open:a',
        'open:a',
        'close:a',
        'close:a',
        'closed:a',
        'open:b',
      ]);
      await manager.dispose();
    },
  );
  test(
    'disk profiles are isolated and previous account data survives reopen',
    () async {
      final root = await Directory.systemTemp.createTemp('elp-db-manager-');
      addTearDown(() => root.delete(recursive: true));
      final opener = AccountDatabaseService(supportDirectory: root);
      final manager = AccountDatabaseManager(opener.openDatabase);
      addTearDown(manager.dispose);
      final owner = await manager.select(a);
      await owner.customStatement('CREATE TABLE fixture_marker (value TEXT)');
      await owner.customStatement(
        "INSERT INTO fixture_marker VALUES ('owner')",
      );
      final reader = await manager.select(
        AccountScope('reader-a', cloudUid: 'a'),
      );
      final marker = await reader
          .customSelect(
            "SELECT name FROM sqlite_master WHERE name = 'fixture_marker'",
          )
          .get();
      expect(marker, isEmpty);
      final restored = await manager.select(a);
      expect(restored, isNot(same(owner)));
      expect(
        (await restored
                .customSelect('SELECT value FROM fixture_marker')
                .getSingle())
            .read<String>('value'),
        'owner',
      );
      await manager.dispose();
    },
  );

  test(
    'purge closes the selected database and blocks reopening until done',
    () async {
      final opener = _Opener();
      final manager = AccountDatabaseManager(opener.openDatabase);
      addTearDown(manager.dispose);
      await manager.select(a);
      final entered = Completer<void>();
      final proceed = Completer<void>();
      final reset = manager.purge(a, (scope) async {
        expect(scope.storageKey, a.storageKey);
        expect(opener.events, ['open:a', 'close:a', 'closed:a']);
        entered.complete();
        await proceed.future;
      });
      await entered.future;
      await expectLater(manager.select(a), throwsStateError);
      final other = manager.select(b);
      proceed.complete();
      await reset;
      await other;
      expect(opener.events, ['open:a', 'close:a', 'closed:a', 'open:b']);
      await manager.select(a);
      expect(opener.opened, hasLength(3));
    },
  );

  test(
    'reset removes only the selected private profile and media files',
    () async {
      final root = await Directory.systemTemp.createTemp('elp-local-reset-');
      addTearDown(() => root.delete(recursive: true));
      final opener = AccountDatabaseService(supportDirectory: root);
      final manager = AccountDatabaseManager(opener.openDatabase);
      addTearDown(manager.dispose);
      final old = await manager.select(a);
      await old.customStatement('CREATE TABLE fixture_marker (value TEXT)');
      await old.customStatement("INSERT INTO fixture_marker VALUES ('old')");
      final media = opener.mediaDirectory(a);
      await media.create(recursive: true);
      await File('${media.path}/old.m4a').writeAsBytes([1, 2, 3]);
      final otherMedia = opener.mediaDirectory(b);
      await otherMedia.create(recursive: true);
      final otherFile = await File('${otherMedia.path}/keep.m4a')
          .writeAsBytes([4]);
      final external = await File('${root.path}/original.m4a')
          .writeAsBytes([5]);
      final other = await manager.select(b);
      await other.customStatement('CREATE TABLE fixture_marker (value TEXT)');
      await other.customStatement("INSERT INTO fixture_marker VALUES ('keep')");
      await manager.purge(a, opener.resetLocalData);
      await manager.purge(a, opener.resetLocalData); // Idempotent.
      expect(await media.exists(), false);
      expect(await otherFile.exists(), true);
      expect(await external.exists(), true);
      expect(
        (await other
                .customSelect('SELECT value FROM fixture_marker')
                .getSingle())
            .read<String>('value'),
        'keep',
      );
      final fresh = await manager.select(a);
      expect(
        await fresh
            .customSelect(
              "SELECT name FROM sqlite_master WHERE name = 'fixture_marker'",
            )
            .get(),
        isEmpty,
      );
      expect(
        (await fresh
                .customSelect('SELECT count(*) AS n FROM sync_outbox')
                .getSingle())
            .read<int>('n'),
        0,
      );
      expect(
        (await fresh
                .customSelect('SELECT count(*) AS n FROM materials')
                .getSingle())
            .read<int>('n'),
        0,
      );
    },
  );

  test('provider invalidation does not close and reopen account DB', () async {
    final opener = _Opener();
    final container = ProviderContainer(
      overrides: [
        accountScopeProvider.overrideWithValue(a),
        accountDatabaseServiceProvider.overrideWith((ref) async => opener),
      ],
    );
    final manager = container.read(accountDatabaseManagerProvider);
    final db = await container.read(localDatabaseProvider.future);
    container.invalidate(localDatabaseProvider);
    expect(await container.read(localDatabaseProvider.future), same(db));
    expect(opener.opened, hasLength(1));
    container.dispose();
    await manager.dispose();
    expect(opener.events, ['open:a', 'close:a', 'closed:a']);
  });
}
