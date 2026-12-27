import 'dart:async';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:english_learning_player/core/media_cache/media_cache_playback_gateway.dart';
import 'package:english_learning_player/features/library/domain/material_repository.dart';
import 'package:english_learning_player/features/player/playback_prewarm_provider.dart';
import 'package:english_learning_player/features/player/services/playback_prewarm_coordinator.dart';
import 'package:flutter_test/flutter_test.dart';

LearningMaterial material(int n, {bool offline = false, String? sha}) =>
    LearningMaterial(
      id: 'lesson-$n',
      ownerId: 'owner',
      title: 'fixture',
      audioAssetId: 'audio-$n',
      status: MaterialStatus.cloudReady,
      createdAt: DateTime.utc(2026),
      byteLength: 1000000,
      hasOfflineAudio: offline,
      audioSha256: sha,
    );

void main() {
  const debounce = Duration(milliseconds: 500);
  test('network heuristic fails closed for unknown, mobile, VPN and mixed', () {
    expect(allowsPlaybackPrefetch([ConnectivityResult.wifi]), isTrue);
    expect(allowsPlaybackPrefetch([ConnectivityResult.ethernet]), isTrue);
    for (final types in <List<ConnectivityResult>>[
      [],
      [ConnectivityResult.none],
      [ConnectivityResult.mobile],
      [ConnectivityResult.vpn],
      [ConnectivityResult.wifi, ConnectivityResult.mobile],
    ]) {
      expect(allowsPlaybackPrefetch(types), isFalse);
    }
  });

  testWidgets(
    'debounces scrolling; prefers first two eligible unique candidates',
    (t) async {
      final seen = <String>[];
      final coordinator = PlaybackPrewarmCoordinator(
        isAllowed: () => true,
        prepare: (m, token, reserve) async {
          seen.add(m.id);
          expect(reserve(PlaybackPrewarmCoordinator.chunkBudget), isTrue);
          expect(reserve(1), isFalse);
          return PlaybackPrewarmCoordinator.chunkBudget;
        },
      );
      addTearDown(coordinator.dispose);
      final owner = Object();
      coordinator.schedule(owner, [material(1)]);
      await t.pump(const Duration(milliseconds: 250));
      coordinator.schedule(owner, [
        material(2, offline: true),
        material(3),
        material(3),
        material(4),
        material(5),
      ]);
      await t.pump(const Duration(milliseconds: 499));
      expect(seen, isEmpty);
      await t.pump(const Duration(milliseconds: 1));
      expect(seen, ['lesson-3', 'lesson-4']);
      coordinator.schedule(owner, [material(3), material(4)]);
      await t.pump(debounce);
      expect(seen, hasLength(2));
    },
  );

  testWidgets(
    'formal playback cancels token and new owner cannot overlap old preparation',
    (t) async {
      final started = <String>[];
      final tokens = <PrewarmCancellation>[];
      final gate = Completer<void>();
      final coordinator = PlaybackPrewarmCoordinator(
        isAllowed: () => true,
        prepare: (m, token, reserve) async {
          started.add(m.id);
          tokens.add(token);
          if (m.id == 'lesson-1') {
            await gate.future;
            expect(reserve(1), isFalse);
          }
          return 0;
        },
      );
      addTearDown(coordinator.dispose);
      final a = Object(), b = Object();
      coordinator.schedule(a, [material(1), material(2)]);
      await t.pump(debounce);
      coordinator.cancel();
      expect(tokens.single.cancelled, isTrue);
      coordinator.schedule(b, [material(3)]);
      coordinator.cancel(owner: a);
      await t.pump(debounce);
      expect(started, ['lesson-1']);
      gate.complete();
      await t.pump();
      expect(started, ['lesson-1', 'lesson-3']);
    },
  );

  testWidgets('rolling attempt cap survives scroll and failed requests', (
    t,
  ) async {
    var now = DateTime.utc(2026);
    var attempts = 0, charged = 0;
    final coordinator = PlaybackPrewarmCoordinator(
      now: () => now,
      isAllowed: () => true,
      prepare: (m, token, reserve) async {
        attempts++;
        if (reserve(PlaybackPrewarmCoordinator.chunkBudget)) {
          charged += PlaybackPrewarmCoordinator.chunkBudget;
        }
        throw StateError('network failure');
      },
    );
    addTearDown(coordinator.dispose);
    final owner = Object();
    for (var i = 0; i < 12; i++) {
      coordinator.schedule(owner, [material(i)]);
      await t.pump(debounce);
    }
    expect(attempts, 8);
    expect(charged, 8 * PlaybackPrewarmCoordinator.chunkBudget);
    now = now.add(const Duration(minutes: 11));
    coordinator.schedule(owner, [material(100)]);
    await t.pump(debounce);
    expect(attempts, 9);
  });

  testWidgets(
    'scope or foreground gate prevents pending work; dispose cancels',
    (t) async {
      var allowed = true;
      var calls = 0;
      final coordinator = PlaybackPrewarmCoordinator(
        isAllowed: () => allowed,
        prepare: (m, token, reserve) async {
          calls++;
          return 0;
        },
      );
      coordinator.schedule(Object(), [material(1)]);
      allowed = false;
      await t.pump(debounce);
      expect(calls, 0);
      allowed = true;
      coordinator.schedule(Object(), [material(2)]);
      coordinator.dispose();
      await t.pump(debounce);
      expect(calls, 0);
    },
  );
}
