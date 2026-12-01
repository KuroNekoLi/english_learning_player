import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/db/account_database_providers.dart';
import '../library/library_dependencies.dart';
import '../sync/firebase_sync_dependencies.dart';
import 'services/material_playback_loader.dart';
import 'services/player_subtitles.dart';

final materialPlaybackLoaderProvider = FutureProvider<MaterialPlaybackLoader>((
  ref,
) async {
  final scope = ref.watch(accountScopeProvider);
  final repository = ref.watch(materialRepositoryProvider.future);
  return MaterialPlaybackService(
    repository: await repository,
    storage: await ref.watch(mediaStoreProvider.future),
    scope: scope,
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
