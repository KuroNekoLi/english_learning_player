import 'dart:async';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/account/account_scope_providers.dart';
import '../../core/diagnostics/playback_diagnostics.dart';
import '../../core/media_cache/media_cache_playback_gateway.dart';
import '../sync/firebase_sync_dependencies.dart';
import '../progress/progress_dependencies.dart';
import 'services/playback_prewarm_coordinator.dart';

/// Conservative interface-type heuristic, not a guarantee of unmetered data.
/// Unknown, cellular, VPN and mixed networks never download speculative audio.
bool allowsPlaybackPrefetch(List<ConnectivityResult> types) =>
    types.isNotEmpty &&
    types.every(
      (type) =>
          type == ConnectivityResult.wifi ||
          type == ConnectivityResult.ethernet,
    );

final playbackPrewarmProvider = Provider<PlaybackPrewarmCoordinator?>((ref) {
  final gateway = ref.watch(mediaCachePlaybackGatewayProvider);
  final scope = ref.watch(accountScopeProvider);
  if (gateway is! PlaybackPrewarmGateway || gateway == null) return null;
  final cache = gateway as PlaybackPrewarmGateway;
  bool current() =>
      ref.mounted &&
      ref.read(accountScopeProvider).ownerId == scope.ownerId &&
      ref.read(accountScopeProvider).cloudUid == scope.cloudUid;
  var allowed = false;
  PlaybackTrace? diagnostic;
  final coordinator = PlaybackPrewarmCoordinator(
    isAllowed: () => current() && !gateway.hasActiveSource(scope.ownerId),
    prepare: (material, cancellation, reserve) async {
      final attemptId = kDebugMode ? diagnostic?.id : null;
      final epoch = gateway.generation(scope.ownerId);
      bool active() =>
          current() &&
          !cancellation.cancelled &&
          gateway.generation(scope.ownerId) == epoch &&
          !gateway.hasActiveSource(scope.ownerId);
      if (!active() || material.ownerId != scope.ownerId) return 0;
      final runtime = await ref.read(firebaseSyncRuntimeProvider.future);
      if (!active() ||
          runtime == null ||
          runtime.scopeId != scope.ownerId ||
          runtime.uid != scope.cloudUid ||
          !await runtime.consent.isCloudSyncEnabled(scope.cloudUid)) {
        return 0;
      }
      await cache.initializeCache();
      // On mobile/unknown network, prepare only local infrastructure.
      if (!active() || !allowed) return 0;
      final descriptor = await runtime.openPlaybackDescriptor(
        material.id,
        hydrate: false,
      );
      if (!active() ||
          !allowed ||
          descriptor == null ||
          !await runtime.isPlaybackCurrent(descriptor)) {
        return 0;
      }
      // The foreground still obtains a fresh server-authorized descriptor;
      // only verified cache chunks and idle HTTP connections are reused.
      int? resume;
      if (material.audioSha256 == descriptor.sha256) {
        try {
          final repository = await ref.read(progressRepositoryProvider.future);
          if (active()) resume = await repository.resumePosition(material.id);
        } catch (_) {
          /* Optional local resume hint. */
        }
      }
      if (!active() || !allowed) return 0;
      return cache.prefetchFirstChunk(
        descriptor,
        isCurrent: (d) async =>
            active() &&
            allowed &&
            await runtime.isPlaybackCurrent(d) &&
            active() &&
            allowed,
        cancellation: cancellation,
        resumePositionMs: resume,
        onOriginReceived: kDebugMode && attemptId != null
            ? (bytes) =>
                  PlaybackDiagnostics.prewarmOriginReceived(attemptId, bytes)
            : null,
        reserve: (bytes) => allowed && active() && reserve(bytes),
      );
    },
    onEvent: kDebugMode
        ? (event, fields) {
            if (event == 'prewarm_begin') {
              diagnostic?.close();
              diagnostic = PlaybackDiagnostics.beginPrewarm();
            }
            diagnostic?.event(event, fields);
            if (event == 'prewarm_end') {
              diagnostic?.close();
              diagnostic = null;
            }
            debugPrint(
              'ELP_PREWARM event=$event outcome=${fields['outcome'] ?? '-'} '
              'chargedBytes=${fields['chargedBytes'] ?? 0} durationMs=${fields['durationMs'] ?? 0}',
            );
          }
        : null,
  );
  final connectivity = Connectivity();
  var networkRevision = 0;
  void update(List<ConnectivityResult> types) {
    final next = allowsPlaybackPrefetch(types);
    if (allowed && !next) coordinator.cancel();
    allowed = next;
  }

  final changes = connectivity.onConnectivityChanged.listen(
    (types) {
      networkRevision++;
      update(types);
    },
    onError: (Object _) {
      networkRevision++;
      update(const []);
    },
  );
  final revision = networkRevision;
  unawaited(
    connectivity
        .checkConnectivity()
        .then<void>((types) {
          if (current() && revision == networkRevision) update(types);
        })
        .catchError((Object _) {}),
  );
  ref.onDispose(() {
    coordinator.dispose();
    if (kDebugMode) {
      diagnostic?.close();
      diagnostic = null;
    }
    unawaited(changes.cancel());
  });
  return coordinator;
});
