import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/db/account_database_providers.dart';
import '../../core/account/account_scope_providers.dart';
import 'data/sqlite_personal_learning_repository.dart';
import 'domain/personal_learning.dart';
import 'learning_notes_view_model.dart';

final personalLearningRepositoryProvider =
    FutureProvider.autoDispose<SqlitePersonalLearningRepository>((ref) async {
      final scope = ref.watch(accountScopeProvider);
      bool current() =>
          ref.mounted &&
          ref.read(accountScopeProvider).ownerId == scope.ownerId &&
          ref.read(accountScopeProvider).cloudUid == scope.cloudUid;
      final db = await ref.watch(localDatabaseProvider.future);
      if (!current()) throw StateError('The selected account has changed.');
      return SqlitePersonalLearningRepository(
        scope: scope,
        database: db,
        isCurrent: current,
      );
    }, retry: (_, _) => null);

typedef PersonalLearningRequest = ({
  String ownerId,
  String cloudUid,
  String materialId,
});
PersonalLearningRequest personalRequest(LearningNotesRequest request) => (
  ownerId: request.ownerId,
  cloudUid: request.cloudUid,
  materialId: request.materialId,
);

final personalLearningProvider = FutureProvider.autoDispose
    .family<PersonalLearningSnapshot, PersonalLearningRequest>((
      ref,
      request,
    ) async {
      final scope = ref.watch(accountScopeProvider);
      bool authorized() =>
          ref.mounted &&
          ref.read(accountScopeProvider).ownerId == request.ownerId &&
          ref.read(accountScopeProvider).cloudUid == request.cloudUid;
      if (scope.ownerId != request.ownerId ||
          scope.cloudUid != request.cloudUid) {
        throw StateError('The selected account has changed.');
      }
      final repo = await ref.watch(personalLearningRepositoryProvider.future);
      if (!authorized() || repo.ownerId != request.ownerId) {
        throw StateError('The selected account has changed.');
      }
      final sub = repo.changes.listen((_) {
        if (ref.mounted) ref.invalidateSelf();
      });
      ref.onDispose(() => unawaited(sub.cancel()));
      final state = await repo.load(request.materialId);
      if (!authorized()) throw StateError('The selected account has changed.');
      return state;
    }, retry: (_, _) => null);

/// Explicit user actions; no writes on view, audio progress, or AI generation.
final personalLearningActionsProvider = Provider<PersonalLearningActions>((
  ref,
) {
  bool allowed(PersonalLearningRequest request) =>
      ref.mounted &&
      ref.read(accountScopeProvider).ownerId == request.ownerId &&
      ref.read(accountScopeProvider).cloudUid == request.cloudUid &&
      request.ownerId == request.cloudUid;
  Future<SqlitePersonalLearningRepository> repository(
    PersonalLearningRequest request,
  ) async {
    if (!allowed(request)) {
      throw StateError('The selected account is read-only or changed.');
    }
    final repo = await ref.read(personalLearningRepositoryProvider.future);
    if (!allowed(request) || repo.ownerId != request.ownerId) {
      throw StateError('The selected account has changed.');
    }
    return repo;
  }

  return PersonalLearningActions(
    setProfile: (request, profile) async {
      final repo = await repository(request);
      await repo.setProfile(profile);
    },
    update: (request, documentId, itemId, {status, saved}) async {
      final repo = await repository(request);
      await repo.update(
        materialId: request.materialId,
        documentId: documentId,
        itemId: itemId,
        status: status,
        saved: saved,
      );
    },
  );
});

final class PersonalLearningActions {
  const PersonalLearningActions({
    required this.setProfile,
    required this.update,
  });
  final Future<void> Function(PersonalLearningRequest, LearnerProfile)
  setProfile;
  final Future<void> Function(
    PersonalLearningRequest,
    String,
    String, {
    StudyStatus? status,
    bool? saved,
  })
  update;
}
