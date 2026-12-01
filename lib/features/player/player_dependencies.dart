import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/db/account_database_providers.dart';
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
  return MaterialPlaybackService(
    repository: await repository,
    storage: await ref.watch(mediaStoreProvider.future),
    scope: scope,
    openRemoteSource: gateway == null
        ? null
        : (id) async {
            final generation = gateway.generation(scope.ownerId);
            bool sameSession() =>
                ref.mounted &&
                ref.read(accountScopeProvider).ownerId == scope.ownerId &&
                ref.read(accountScopeProvider).cloudUid == scope.cloudUid &&
                gateway.generation(scope.ownerId) == generation;
            if (!sameSession()) return null;
            final runtime = await ref.read(firebaseSyncRuntimeProvider.future);
            if (!sameSession() ||
                runtime == null ||
                runtime.scopeId != scope.ownerId ||
                runtime.uid != scope.cloudUid) {
              return null;
            }
            final descriptor = await runtime.openPlaybackDescriptor(id);
            if (!sameSession() || descriptor == null) return null;
            return gateway.open(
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
            );
          },
    openStream: (id) async {
      final runtime = await ref.read(firebaseSyncRuntimeProvider.future);
      if (!ref.mounted || runtime?.scopeId != scope.ownerId) return null;
      return runtime?.openStream(id);
    },
  );
}, retry: (_, _) => null);

final playerSubtitlesProvider = FutureProvider<PlayerSubtitles>((ref) async {
  return PlayerSubtitles(await ref.watch(materialRepositoryProvider.future));
}, retry: (_, _) => null);
