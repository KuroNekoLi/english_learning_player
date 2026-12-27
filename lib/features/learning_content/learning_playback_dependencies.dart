import 'dart:async';

import '../../core/audio/audio_engine.dart';
import 'domain/learning_document.dart';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/account/account_scope_providers.dart';
import '../subtitles/domain/subtitle_models.dart';
import 'domain/learning_playback_index.dart';
import 'learning_content_dependencies.dart';
import 'domain/learning_content_repository.dart';

typedef LearningPlaybackRequest = ({
  String ownerId,
  String cloudUid,
  String materialId,
  SubtitleTrack english,
  SubtitleTrack? chinese,
});

final learningPlaybackIndexProvider = FutureProvider.autoDispose
    .family<LearningPlaybackIndex?, LearningPlaybackRequest>((
      ref,
      request,
    ) async {
      final scope = ref.watch(accountScopeProvider);
      if (scope.ownerId != request.ownerId ||
          scope.cloudUid != request.cloudUid) {
        return null;
      }
      final repo = await ref.watch(learningContentRepositoryProvider.future);
      if (!ref.mounted || repo.ownerId != scope.ownerId) return null;
      if (repo is LearningChangeFeed) {
        final subscription = (repo as LearningChangeFeed).changes.listen((_) {
          if (ref.mounted) ref.invalidateSelf();
        });
        ref.onDispose(() => unawaited(subscription.cancel()));
      }
      final snapshot = await repo.current(request.materialId);
      if (!ref.mounted) return null;
      return LearningPlaybackIndex.build(
        snapshot,
        request.english,
        request.chinese,
      );
    }, retry: (_, _) => null);

/// Explicit clip request always checks the latest persisted document and the
/// selected player track. AI text and a cached UI range cannot authorize audio.
final learningClipRangeProvider =
    Provider<
      Future<TimeRange?> Function(
        LearningPlaybackRequest request,
        String documentId,
        String itemId,
        int occurrenceIndex,
        int? durationMs,
      )
    >((ref) {
      return (request, documentId, itemId, occurrenceIndex, durationMs) async {
        bool allowed() =>
            ref.mounted &&
            ref.read(accountScopeProvider).ownerId == request.ownerId &&
            ref.read(accountScopeProvider).cloudUid == request.cloudUid;
        if (!allowed()) return null;
        final repo = await ref.read(learningContentRepositoryProvider.future);
        if (!allowed() || repo.ownerId != request.ownerId) return null;
        final snapshot = await repo.current(request.materialId);
        if (!allowed() ||
            snapshot?.revision.documentId != documentId ||
            LearningPlaybackIndex.build(
                  snapshot,
                  request.english,
                  request.chinese,
                ) ==
                null) {
          return null;
        }
        final doc = snapshot!.validated!;
        final item = doc.items.where((i) => i['itemId'] == itemId).firstOrNull;
        if (item == null) return null;
        final occurrences = (item['occurrences'] as List<Object?>)
            .cast<LearningJson>();
        if (occurrenceIndex < 0 || occurrenceIndex >= occurrences.length) {
          return null;
        }
        final occurrence = occurrences[occurrenceIndex];
        final sentence = doc.source.sentences
            .where((s) => s.id == occurrence['sentenceId'])
            .firstOrNull;
        if (sentence == null) return null;
        final range = doc.source.playbackRange(
          sentence.spans,
          offsetMs: request.english.offsetMs,
          durationMs: durationMs,
        );
        return range == null ? null : TimeRange(range.startMs, range.endMs);
      };
    });
