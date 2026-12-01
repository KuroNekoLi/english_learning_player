import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:english_learning_player/core/media_cache/cache_key.dart';
import 'package:english_learning_player/core/media_cache/cache_lease.dart';
import 'package:english_learning_player/core/media_cache/cache_policy.dart';
import 'package:english_learning_player/core/media_cache/media_cache_manager.dart';
import 'package:english_learning_player/core/media_cache/remote_playback_descriptor.dart';

import '../../fakes/fake_cache_backend.dart';

void main() {
  late DateTime now;
  late FakeCacheBackend backend;
  late MediaCacheManager manager;
  final data = Uint8List.fromList([1, 2, 3, 4]);
  RemotePlaybackDescriptor descriptor({
    String profile = 'owner',
    String cloud = 'owner',
    String material = 'lesson',
    String version = 'a',
    String signature = 'first',
    int size = 10,
  }) => RemotePlaybackDescriptor(
    profileId: profile,
    cloudUid: cloud,
    materialId: material,
    sha256: List.filled(64, version).join(),
    byteLength: size,
    mediaType: 'audio/mp4',
    storagePath: 'assets/lesson',
    uri: Uri.https('storage.googleapis.com', '/lesson', {'sig': signature}),
    expiresAt: now.add(const Duration(hours: 1)),
  );
  Future<CacheLease> open(RemotePlaybackDescriptor d) async =>
      (await manager.open(d, (_) async => true))!;
  MediaCacheManager create({int max = 8}) => MediaCacheManager(
    backend,
    CachePolicy(maxBytes: max, chunkBytes: 4),
    now: () => now,
  );

  setUp(() {
    now = DateTime.utc(2026, 12, 1);
    backend = FakeCacheBackend();
    manager = create();
  });

  test('stable key ignores signature; isolates profile, owner and version', () {
    final key = descriptor().key;
    expect(descriptor(signature: 'second').key, key);
    expect(descriptor(profile: 'reader').key, isNot(key));
    expect(descriptor(cloud: 'other').key, isNot(key));
    expect(descriptor(version: 'b').key, isNot(key));
    expect(descriptor(material: 'other').key, isNot(key));
    expect(() => descriptor(version: 'z'), throwsArgumentError);
    expect(CacheKey.scopeFor('owner'), key.scope);
  });

  test('reuse after normal close and reauthorize every open', () async {
    final first = await open(descriptor());
    expect(await manager.writeChunk(first, 0, data), isTrue);
    await manager.close();
    manager = create();
    expect(await manager.open(descriptor(), (_) async => false), isNull);
    final next = await open(descriptor(signature: 'new'));
    expect(await manager.readChunk(next, 0), data);
    expect(backend.writes, 1);
  });

  test('reader and changed media version miss existing owner cache', () async {
    final first = await open(descriptor());
    await manager.writeChunk(first, 0, data);
    await manager.release(first);
    final reader = await open(descriptor(profile: 'reader'));
    expect(await manager.readChunk(reader, 0), isNull);
    final version = await open(descriptor(version: 'b'));
    expect(await manager.readChunk(version, 0), isNull);
  });

  test('LRU evicts least recently read across profiles', () async {
    final a = await open(descriptor());
    await manager.writeChunk(a, 0, data);
    await manager.release(a);
    now = now.add(const Duration(seconds: 1));
    final b = await open(descriptor(material: 'b'));
    await manager.writeChunk(b, 0, data);
    await manager.release(b);
    now = now.add(const Duration(seconds: 1));
    final aAgain = await open(descriptor());
    expect(await manager.readChunk(aAgain, 0), data);
    await manager.release(aAgain);
    final c = await open(descriptor(profile: 'reader'));
    await manager.writeChunk(c, 0, data);
    expect(
      backend.index.keys.map((id) => id.key),
      containsAll([a.descriptor.key, c.descriptor.key]),
    );
    expect(
      backend.index.keys.map((id) => id.key),
      isNot(contains(b.descriptor.key)),
    );
    expect((await manager.stats()).bytes, 8);
  });

  test(
    'pinned active entries cannot be evicted; write bypasses capacity',
    () async {
      final a = await open(descriptor());
      await manager.writeChunk(a, 0, data);
      await manager.writeChunk(a, 1, data);
      final b = await open(descriptor(material: 'b'));
      expect(await manager.writeChunk(b, 0, data), isFalse);
      await manager.release(a);
      expect(await manager.writeChunk(b, 0, data), isTrue);
      expect((await manager.stats()).bytes, 8);
    },
  );

  test('manual clear defers pinned entries and disallows new writes', () async {
    final a = await open(descriptor());
    await manager.writeChunk(a, 0, data);
    await manager.clear('owner');
    expect((await manager.stats()).pendingDeleteBytes, 4);
    expect(await manager.readChunk(a, 0), data);
    expect(await manager.writeChunk(a, 1, data), isFalse);
    expect(await manager.open(descriptor(), (_) async => true), isNull);
    await manager.release(a);
    expect((await manager.stats()).bytes, 0);
  });

  test('TTL expires idle but not active entries', () async {
    final a = await open(descriptor());
    await manager.writeChunk(a, 0, data);
    now = now.add(const Duration(days: 30));
    await manager.trim();
    expect((await manager.stats()).bytes, 4);
    await manager.release(a);
    expect((await manager.stats()).bytes, 0);
  });

  test('logout invalidates old lease and in-flight authorization', () async {
    final a = await open(descriptor());
    await manager.writeChunk(a, 0, data);
    final gate = Completer<bool>();
    final started = Completer<void>();
    final pending = manager.open(descriptor(), (_) {
      started.complete();
      return gate.future;
    });
    await started.future;
    await manager.revokeScope('owner');
    gate.complete(true);
    expect(await pending, isNull);
    await expectLater(manager.writeChunk(a, 1, data), throwsStateError);
    await expectLater(manager.readChunk(a, 0), throwsStateError);
    expect(await manager.open(descriptor(), (_) async => true), isNull);
    expect((await manager.stats()).bytes, 0);
    expect(await open(descriptor(profile: 'reader')), isNotNull);
  });

  test('invalidate old version keeps new version independent', () async {
    final a = await open(descriptor());
    final b = await open(descriptor(version: 'b'));
    await manager.writeChunk(a, 0, data);
    await manager.writeChunk(b, 0, data);
    await manager.invalidate(a.descriptor.key);
    await expectLater(manager.readChunk(a, 0), throwsStateError);
    expect(await manager.readChunk(b, 0), data);
    expect((await manager.stats()).bytes, 4);
  });

  test('corrupt bytes become a miss and invalid writes are rejected', () async {
    final a = await open(descriptor());
    await manager.writeChunk(a, 0, data);
    backend.payloads.values.single[0] = 99;
    expect(await manager.readChunk(a, 0), isNull);
    expect((await manager.stats()).bytes, 0);
    await expectLater(manager.writeChunk(a, 2, data), throwsArgumentError);
    expect(await manager.writeChunk(a, 2, Uint8List.fromList([1, 2])), isTrue);
    await expectLater(manager.readChunk(a, 3), throwsRangeError);
  });

  test(
    'recover orphan, missing payload and pending delete on restart',
    () async {
      final a = await open(descriptor());
      await manager.writeChunk(a, 0, data);
      await manager.writeChunk(a, 1, data);
      await manager.clear('owner');
      final ids = backend.index.keys.toList();
      backend.payloads.remove(ids.first);
      final orphan = (key: a.descriptor.key, chunkBytes: 4, index: 2);
      backend.payloads[orphan] = Uint8List(2);
      manager = create();
      expect((await manager.stats()).bytes, 0);
      expect(backend.payloads, isEmpty);
    },
  );

  test(
    'disable stops new writes; active lease survives until release',
    () async {
      final a = await open(descriptor());
      await manager.writeChunk(a, 0, data);
      await manager.setPolicy(CachePolicy(maxBytes: 0, chunkBytes: 4));
      expect(await manager.writeChunk(a, 1, data), isFalse);
      expect(await manager.open(descriptor(), (_) async => true), isNull);
      await manager.release(a);
      expect((await manager.stats()).bytes, 0);
    },
  );

  test(
    'concurrent writes respect shared capacity and immutable chunks',
    () async {
      final a = await open(descriptor());
      final results = await Future.wait([
        manager.writeChunk(a, 0, data),
        manager.writeChunk(a, 0, data),
        manager.writeChunk(a, 1, data),
        manager.writeChunk(a, 2, Uint8List(2)),
      ]);
      expect(results, [true, true, true, false]);
      expect(backend.writes, 2);
      expect((await manager.stats()).bytes, 8);
      await expectLater(
        manager.writeChunk(a, 0, Uint8List(4)),
        throwsStateError,
      );
      expect(await manager.readChunk(a, 0), data);
    },
  );

  test('expired and foreign leases cannot read cached bytes', () async {
    final a = await open(descriptor());
    await manager.writeChunk(a, 0, data);
    await expectLater(
      manager.readChunk(CacheLease(a.descriptor), 0),
      throwsStateError,
    );
    now = now.add(const Duration(hours: 1));
    await expectLater(manager.readChunk(a, 0), throwsStateError);
    expect(await manager.open(a.descriptor, (_) async => true), isNull);
  });
}
