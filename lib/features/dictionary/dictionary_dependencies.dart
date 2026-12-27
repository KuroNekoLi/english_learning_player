import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/account/account_scope_providers.dart';
import '../../core/audio/audio_engine_provider.dart';
import '../../core/audio/speech_playback.dart';
import '../../core/db/account_database_providers.dart';
import '../../core/firebase/firebase_http.dart';
import '../library/library_dependencies.dart';
import '../player/player_dependencies.dart';
import '../player/player_view_model.dart';
import 'data/dictionary_api.dart';
import 'data/dictionary_repository.dart';
import 'data/original_context_playback.dart';

export 'providers/word_bank_providers.dart';

final dictionaryRepositoryProvider = FutureProvider<DictionaryRepository>((
  ref,
) async {
  final api = BlackCatNewsDictionaryApi(createFirebaseHttp());
  ref.onDispose(api.close);
  return SqliteDictionaryRepository(
    database: await ref.watch(localDatabaseProvider.future),
    api: api,
  );
}, retry: (_, _) => null);

final originalContextPlaybackProvider = FutureProvider<OriginalContextPlayback>(
  (ref) async {
    final audio = ref.watch(audioEngineProvider);
    final scope = ref.watch(accountScopeProvider);
    final materials = await ref.watch(materialRepositoryProvider.future);
    final loader = await ref.watch(materialPlaybackLoaderProvider.future);
    final playback = OriginalContextPlayback(
      audio,
      materials,
      loader,
      scope,
      ref.watch(speechPlaybackProvider),
      () => ref
          .read(playerViewModelProvider.notifier)
          .suspendForOriginalContext(),
      (resume) => ref
          .read(playerViewModelProvider.notifier)
          .resumeAfterOriginalContext(resume),
    );
    ref.onDispose(() => unawaited(playback.dispose()));
    return playback;
  },
  retry: (_, _) => null,
);
