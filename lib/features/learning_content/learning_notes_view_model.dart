import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'domain/learning_content_repository.dart';

import '../../core/account/account_scope_providers.dart';
import '../dictionary/domain/original_word_context.dart';
import 'learning_content_dependencies.dart';
import 'domain/learning_notes.dart';

typedef LearningNotesRequest = ({
  String ownerId,
  String cloudUid,
  String materialId,
  String materialTitle,
  String? documentId,
});

final learningNotesProvider = FutureProvider.autoDispose
    .family<LearningNotesState, LearningNotesRequest>((ref, request) async {
      final scope = ref.watch(accountScopeProvider);
      bool authorized() =>
          ref.mounted &&
          ref.read(accountScopeProvider).ownerId == request.ownerId &&
          ref.read(accountScopeProvider).cloudUid == request.cloudUid;
      if (scope.ownerId != request.ownerId ||
          scope.cloudUid != request.cloudUid) {
        throw StateError('The selected account has changed.');
      }
      final repo = await ref.watch(learningContentRepositoryProvider.future);
      if (!authorized() || repo.ownerId != request.ownerId) {
        throw StateError('The selected account has changed.');
      }
      if (repo is LearningChangeFeed) {
        final subscription = (repo as LearningChangeFeed).changes.listen((_) {
          if (ref.mounted) ref.invalidateSelf();
        });
        ref.onDispose(() => unawaited(subscription.cancel()));
      }
      final snapshot = request.documentId == null
          ? await repo.current(request.materialId)
          : await repo.revision(request.materialId, request.documentId!);
      final history = await repo.history(request.materialId);
      final pending = await repo.pendingCount(request.materialId);
      if (!authorized()) throw StateError('The selected account has changed.');
      return projectLearningNotes(
        snapshot: snapshot,
        materialTitle: request.materialTitle,
        history: history,
        pendingCount: pending,
      );
    }, retry: (_, _) => null);

/// Revalidate on explicit dictionary opening before attaching a source context.
/// Historical/stale content may be looked up, but cannot supply audio anchors.
final learningDictionaryContextProvider =
    Provider<
      Future<OriginalWordContext?> Function(
        LearningNotesRequest request,
        String itemId,
        int occurrenceIndex,
      )
    >((ref) {
      return (request, itemId, occurrenceIndex) async {
        bool authorized() =>
            ref.mounted &&
            ref.read(accountScopeProvider).ownerId == request.ownerId &&
            ref.read(accountScopeProvider).cloudUid == request.cloudUid;
        if (!authorized()) return null;
        final repo = await ref.read(learningContentRepositoryProvider.future);
        if (!authorized() || repo.ownerId != request.ownerId) return null;
        final snapshot = await repo.current(request.materialId);
        if (!authorized() ||
            snapshot?.canLocate != true ||
            snapshot!.revision.documentId != request.documentId) {
          return null;
        }
        final notes = projectLearningNotes(
          snapshot: snapshot,
          materialTitle: request.materialTitle,
          history: const [],
          pendingCount: 0,
        );
        for (final item in notes.notes) {
          if (item.id == itemId &&
              item.category == LearningNotesCategory.vocabulary &&
              occurrenceIndex >= 0 &&
              occurrenceIndex < item.contexts.length) {
            return item.contexts[occurrenceIndex].originalContext;
          }
        }
        return null;
      };
    });
