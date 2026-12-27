import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/audio/audio_engine.dart';
import '../../../core/account/account_scope_providers.dart';
import '../../../core/sync/sync_contracts.dart';
import '../../library/library_dependencies.dart';
import '../../library/domain/material_repository.dart';
import '../../player/services/material_playback_loader.dart';
import '../../sync/data/firebase_material_transport.dart';
import '../../sync/data/firebase_subtitle_sync.dart';
import '../domain/news_catalog.dart';
import 'shared_newsroom_client.dart';

final sharedOriginalLoaderProvider =
    Provider<MaterialPlaybackLoader? Function(IssueInfo)>((ref) {
      final client = ref.watch(sharedNewsroomClientProvider);
      final scope = ref.watch(accountScopeProvider);
      return (issue) {
        if (client == null || client.uid != scope.cloudUid) return null;
        bool current() =>
            ref.mounted &&
            !ref.read(localResetGateProvider) &&
            identical(ref.read(accountScopeProvider), scope) &&
            client.session.uid == client.uid;
        return _SharedOriginalLoader(client, issue, current, (item) async {
          final repo = await ref.read(sqliteMaterialRepositoryProvider.future);
          if (!current()) throw _accountChanged;
          await repo.rememberSharedPlayback(item);
        });
      };
    });

const _accountChanged = SyncFailure(
  SyncFailureKind.unauthenticated,
  'account_changed',
);
const _editionChanged = SyncFailure(
  SyncFailureKind.invalidData,
  'shared_edition_changed',
);

final class _SharedOriginalLoader implements MaterialPlaybackLoader {
  const _SharedOriginalLoader(
    this.client,
    this.issue,
    this.current,
    this.remember,
  );

  final SharedNewsroomClient client;
  final IssueInfo issue;
  final bool Function() current;
  final Future<void> Function(CloudMaterialMetadata) remember;

  @override
  Future<MaterialPlaybackBundle> load(LearningMaterial material) async {
    if (!current()) throw _accountChanged;
    if (!material.isPlatform || material.id != issue.materialId) {
      throw _editionChanged;
    }
    final transport = FirebaseMaterialTransport(
      client.endpoint,
      client.session,
      client.http,
    );
    final path = ['platformCatalog', 'v1', 'materials', material.id];
    final fields = await transport.documents.readPlatformDocument(path);
    if (fields == null) throw _editionChanged;
    final metadata = CloudMaterialMetadata.fromDocument(
      client.uid,
      fields,
      scopeOverride: 'platform',
    );
    if (!current()) throw _accountChanged;
    if (metadata.materialId != material.id ||
        metadata.sha256 != issue.audioSha256) {
      throw _editionChanged;
    }
    final tracksFuture = FirebaseSubtitleSync.readSharedTracks(
      transport.documents,
      uid: client.uid,
      ownerId: material.ownerId,
      materialId: material.id,
      englishSha256: issue.subtitleSha256,
    );
    final (uri, tracks) = await (
      transport.requestPlaybackUri(client.uid, metadata),
      tracksFuture,
    ).wait;
    if (!current()) throw _accountChanged;
    await remember(metadata);
    if (!current()) throw _accountChanged;
    return MaterialPlaybackBundle(
      material: material,
      source: MediaSource(materialId: material.id, uri: uri),
      subtitleTracks: tracks,
    );
  }
}
