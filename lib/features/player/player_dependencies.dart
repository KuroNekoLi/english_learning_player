import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/account/account_scope_providers.dart';
import '../../core/audio/audio_engine.dart';
import '../../core/diagnostics/playback_diagnostics.dart';
import '../../core/media_cache/media_cache_playback_gateway.dart';
import '../library/library_dependencies.dart';
import '../sync/firebase_sync_dependencies.dart';
import 'services/material_playback_loader.dart';
import 'services/player_subtitles.dart';

final materialPlaybackLoaderProvider = FutureProvider<MaterialPlaybackLoader>((
  ref,
) async {
  final scope = ref.watch(accountScopeProvider);
  final repository = ref.watch(materialRepositoryProvider.future);
  final gateway = ref.watch(mediaCachePlaybackGatewayProvider);
  bool current() =>
      ref.mounted &&
      !ref.read(localResetGateProvider) &&
      ref.read(accountScopeProvider).ownerId == scope.ownerId &&
      ref.read(accountScopeProvider).cloudUid == scope.cloudUid;
  Future<FirebaseSyncRuntime?> runtimeForScope() async {
    if (!current()) return null;
    final runtime = await ref.read(firebaseSyncRuntimeProvider.future);
    if (!current() ||
        runtime == null ||
        runtime.scopeId != scope.ownerId ||
        runtime.uid != scope.cloudUid ||
        !await runtime.consent.isCloudSyncEnabled(scope.cloudUid)) {
      return null;
    }
    return current() ? runtime : null;
  }

  Future<MediaSource?> remote(String id, {required bool hydrate}) async {
    final trace = PlaybackDiagnostics.startupFor(id);
    final cache = gateway;
    if (cache == null) return null;
    final generation = cache.generation(scope.ownerId);
    bool sameSession() =>
        current() && cache.generation(scope.ownerId) == generation;
    final runtime = await runtimeForScope();
    if (!sameSession() || runtime == null) return null;
    final descriptor = await traceStartupStage(
      trace,
      'remote_descriptor',
      () => runtime.openPlaybackDescriptor(id, hydrate: hydrate),
    );
    if (!sameSession() || descriptor == null) return null;
    final source = await traceStartupStage(
      trace,
      'cache_gateway_open',
      () => cache.open(
        descriptor,
        isCurrent: (d) async =>
            sameSession() &&
            await runtime.isPlaybackCurrent(d) &&
            sameSession(),
        refresh: (d) async {
          if (!sameSession()) return null;
          final next = await runtime.refreshPlaybackDescriptor(d);
          return sameSession() ? next : null;
        },
      ),
    );
    if (!sameSession() ||
        !await runtime.consent.isCloudSyncEnabled(scope.cloudUid)) {
      await source.release?.call();
      return null;
    }
    return source;
  }

  Future<Uri?> stream(String id, {required bool hydrate}) async {
    final trace = PlaybackDiagnostics.startupFor(id);
    final runtime = await runtimeForScope();
    final uri = await traceStartupStage(
      trace,
      'remote_stream_uri',
      () async => await runtime?.openStream(id, hydrate: hydrate),
    );
    return current() &&
            runtime != null &&
            await runtime.consent.isCloudSyncEnabled(scope.cloudUid) &&
            current()
        ? uri
        : null;
  }

  return MaterialPlaybackService(
    repository: await repository,
    storage: await ref.watch(mediaStoreProvider.future),
    scope: scope,
    openRemoteSource: gateway == null
        ? null
        : (id) => remote(id, hydrate: true),
    openProgressiveRemoteSource: gateway == null
        ? null
        : (id) => remote(id, hydrate: false),
    openStream: (id) => stream(id, hydrate: true),
    openProgressiveStream: (id) => stream(id, hydrate: false),
    refreshSubtitles: (id, onDownload) async {
      final runtime = await runtimeForScope();
      await runtime?.preparePlaybackSubtitles(id, onDownload: onDownload);
    },
    refreshProgress: (id) async {
      final runtime = await runtimeForScope();
      await runtime?.preparePlaybackProgress(id);
    },
    refreshLearning: (id) async {
      final runtime = await runtimeForScope();
      await runtime?.preparePlaybackLearning(id);
    },
  );
}, retry: (_, _) => null);

final playerSubtitlesProvider = FutureProvider<PlayerSubtitles>((ref) async {
  return PlayerSubtitles(await ref.watch(materialRepositoryProvider.future));
}, retry: (_, _) => null);

/// Additional time allowed for cloud resume after the audio source is ready.
final playerRemoteResumeBudgetProvider = Provider<Duration>(
  // Use a result that is already available, but never hold audio open while
  // waiting for a remote progress read. A late result remains data-only.
  (ref) => Duration.zero,
);

/// Deadline for obtaining a source descriptor/cache lease, before the audio
/// engine takes ownership. Native decoder cancellation is a separate concern.
final playerSourceOpenBudgetProvider = Provider<Duration>(
  (ref) => const Duration(seconds: 20),
);
