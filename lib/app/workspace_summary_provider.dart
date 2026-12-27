import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/account/account_scope_providers.dart';
import '../features/library/library_view_model.dart';
import '../features/listening_edition/providers/edition_view_model.dart';

final class WorkspaceSummary {
  const WorkspaceSummary({
    required this.downloadedCount,
    required this.paceLabel,
    required this.dailyMinutesGoal,
    required this.completedCount,
    required this.dueCount,
  });

  final int? downloadedCount;
  final String paceLabel;
  final int dailyMinutesGoal;
  final int completedCount;
  final int dueCount;
}

final workspaceSummaryProvider = Provider<WorkspaceSummary>((ref) {
  final scope = ref.watch(accountScopeProvider);
  final items = ref.watch(libraryViewModelProvider).asData?.value;
  final downloaded = items
      ?.where(
        (m) => m.ownerId == scope.ownerId && !m.isPlatform && m.hasOfflineAudio,
      )
      .length;
  final journal = ref.watch(editionProvider);
  final now = DateTime.now();
  final due = journal.saved
      .where(
        (key) =>
            RegExp(r'^story-[-]?\d+-.+').hasMatch(key) && journal.due(key, now),
      )
      .length;
  final paceLabel = switch (journal.paceGoal) {
    'easy' => '輕鬆入門',
    'challenge' => '原速挑戰',
    _ => '日常新聞',
  };
  return WorkspaceSummary(
    downloadedCount: downloaded,
    paceLabel: paceLabel,
    dailyMinutesGoal: journal.dailyMinutesGoal,
    completedCount: journal.done.length,
    dueCount: due,
  );
});
