import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../../core/account/account_scope.dart';
import '../../../core/design_system/editorial_tokens.dart';
import '../../learning/domain/learning_session.dart';
import '../../learning_content/domain/learning_content_repository.dart';
import '../../learning_content/domain/learning_notes.dart';
import '../../learning_content/domain/learning_playback_index.dart';
import '../../learning_content/learning_playback_dependencies.dart';
import '../../learning_content/widgets/learning_notes_page.dart';
import '../../library/domain/material_repository.dart';
import '../player_view_model.dart';
import '../subtitle_follow_controller.dart';
import '../subtitle_style.dart';
import 'player_status_widgets.dart';
import 'subtitle_empty_state.dart';
import 'subtitle_transcript.dart';

final class PlayerTranscriptWorkspace extends StatelessWidget {
  const PlayerTranscriptWorkspace({
    super.key,
    required this.material,
    required this.scope,
    required this.state,
    required this.viewModel,
    required this.style,
    required this.savedWords,
    required this.indexRequest,
    required this.desktop,
    required this.focusedReading,
    required this.split,
    required this.activeTab,
    required this.splitTab,
    required this.contextualOpen,
    required this.noteRevision,
    required this.transcriptRevision,
    required this.initialCueId,
    required this.documentId,
    required this.highlight,
    required this.followController,
    required this.onOpenSubtitleSettings,
    required this.onOpenContextual,
    required this.onSelectSplitTab,
    required this.onLocatedInNotes,
  });

  final LearningMaterial material;
  final AccountScope scope;
  final PlayerViewState state;
  final PlayerViewModel viewModel;
  final SubtitleStyle style;
  final Set<String> savedWords;
  final LearningPlaybackRequest? indexRequest;
  final bool desktop;
  final bool focusedReading;
  final bool split;
  final int activeTab;
  final int splitTab;
  final bool contextualOpen;
  final int noteRevision;
  final int transcriptRevision;
  final String? initialCueId;
  final String? documentId;
  final LearningHighlight? highlight;
  final SubtitleFollowController followController;
  final VoidCallback onOpenSubtitleSettings;
  final Future<void> Function(
    LearningPlaybackRequest request,
    LearningPlaybackIndex index,
    String cueId,
    List<LearningHighlight> items, {
    LearningHighlight? selected,
  })
  onOpenContextual;
  final ValueChanged<int> onSelectSplitTab;
  final ValueChanged<bool> onLocatedInNotes;

  Widget _notesPanel(int notesTab, bool followCurrent) => Column(
    children: [
      if (!state.isReady)
        const PlayerWorkspaceStatusStrip(
          label: '目前可閱讀教材，原音控制尚未就緒',
          loading: false,
        ),
      if (state.learningSyncing)
        const PlayerWorkspaceStatusStrip(label: '正在同步學習教材…'),
      if (state.learningSyncFailed)
        PlayerWorkspaceStatusStrip(
          label: '教材同步暫時失敗，顯示可用的本機教材',
          loading: false,
          onRetry: () => unawaited(viewModel.retryLearning()),
        ),
      Expanded(
        child: LearningNotesPage(
          key: ValueKey(
            'embedded-notes-${scope.ownerId}-${scope.cloudUid}-${material.id}-$noteRevision-$notesTab-$followCurrent',
          ),
          request: (
            ownerId: scope.ownerId,
            cloudUid: scope.cloudUid,
            materialId: material.id,
            materialTitle: material.title,
            documentId: null,
          ),
          embedded: true,
          initialFollowCurrentCue: followCurrent,
          guardPlayer: true,
          categories: notesTab == 1
              ? const [
                  LearningNotesCategory.vocabulary,
                  LearningNotesCategory.expression,
                ]
              : const [
                  LearningNotesCategory.grammar,
                  LearningNotesCategory.sentenceAnalysis,
                ],
          initialCategory: notesTab == 1
              ? (highlight?.kind == LearningItemKind.expression
                    ? LearningNotesCategory.expression
                    : LearningNotesCategory.vocabulary)
              : (highlight?.kind == LearningItemKind.sentenceAnalysis
                    ? LearningNotesCategory.sentenceAnalysis
                    : LearningNotesCategory.grammar),
          initialCueId: initialCueId,
          initialItemId: highlight?.itemId,
          initialOccurrenceIndex: highlight?.occurrenceIndex,
          initialDocumentId: documentId,
          onLocated: () => onLocatedInNotes(followCurrent),
        ),
      ),
    ],
  );

  @override
  Widget build(BuildContext context) {
    final request = indexRequest;
    return Padding(
      padding: EdgeInsets.symmetric(horizontal: desktop ? EditorialSpacing.lg : 0),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Expanded(
            flex: 7,
            child: IndexedStack(
              index: activeTab == 0 ? 0 : 1,
              sizing: StackFit.expand,
              children: [
                Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (state.timeline != null && state.isLoading)
                      const PlayerWorkspaceStatusStrip(label: '字幕已就緒 · 正在準備音訊'),
                    Expanded(
                      child: state.timeline == null
                          ? (state.subtitlesPending
                                ? PlayerSubtitlePreparationPanel(
                                    phase: state.subtitlePhase,
                                    audioReady: state.isReady,
                                  )
                                : state.subtitlePhase == SubtitleLoadPhase.failed
                                ? PlayerSubtitlePreparationPanel(
                                    phase: state.subtitlePhase,
                                    audioReady: state.isReady,
                                    onRetry: () =>
                                        unawaited(viewModel.retrySubtitles()),
                                  )
                                : SubtitleEmptyState(
                                    onImport: state.isReady
                                        ? onOpenSubtitleSettings
                                        : null,
                                  ))
                          : Center(
                              child: ConstrainedBox(
                                constraints: BoxConstraints(
                                  maxWidth: desktop && !focusedReading
                                      ? double.infinity
                                      : style.readingWidth,
                                ),
                                child: Consumer(
                                  builder: (context, ref, _) {
                                    final asyncIndex = request == null
                                        ? null
                                        : ref.watch(
                                            learningPlaybackIndexProvider(
                                              request,
                                            ),
                                          );
                                    final index = asyncIndex?.value;
                                    return SubtitleTranscript(
                                      key: ValueKey(
                                        '${material.id}:${state.englishTrack!.id}:${state.englishTrack!.revision}:${state.subtitleTracks.length}:$transcriptRevision',
                                      ),
                                      timeline: state.timeline!,
                                      style: style,
                                      savedWords: savedWords,
                                      learningIndex: index,
                                      transportReady:
                                          state.isReady &&
                                          state.learning != null,
                                      followSuspended:
                                          contextualOpen || activeTab != 0,
                                      followController: followController,
                                      onLearningTap:
                                          index == null || request == null
                                          ? null
                                          : (cueId, selectedHighlight) {
                                              final lineIndex = state.timeline!
                                                  .indexOf(cueId);
                                              if (lineIndex == null) return;
                                              final text = state
                                                  .timeline!
                                                  .lines[lineIndex]
                                                  .english
                                                  .replaceAll(
                                                    RegExp(r'\s+'),
                                                    ' ',
                                                  )
                                                  .trim();
                                              final items = index.itemsForCue(
                                                cueId,
                                                text,
                                              );
                                              unawaited(
                                                onOpenContextual(
                                                  request,
                                                  index,
                                                  cueId,
                                                  items,
                                                  selected: selectedHighlight,
                                                ),
                                              );
                                            },
                                      onLearningCueTap:
                                          index == null || request == null
                                          ? null
                                          : (cueId, items) => unawaited(
                                              onOpenContextual(
                                                request,
                                                index,
                                                cueId,
                                                items,
                                              ),
                                            ),
                                      materialId: material.id,
                                      materialTitle: material.title,
                                      visibility:
                                          state.learning?.subtitleVisibility ??
                                          state.normalVisibility,
                                      intensive:
                                          state.learning?.mode ==
                                          LearningMode.intensive,
                                      activeCueId:
                                          state.learning?.currentCue?.id,
                                      playing: state.playback?.playing == true,
                                      isCurrentCueBookmarked:
                                          state.isCurrentCueBookmarked,
                                      onPlayCue: viewModel.playCue,
                                      onTogglePlayback:
                                          viewModel.togglePlayback,
                                      bookmarkReady:
                                          state.bookmarkPhase !=
                                          BookmarkLoadPhase.loading,
                                      onBookmark: viewModel.toggleBookmark,
                                    );
                                  },
                                ),
                              ),
                            ),
                    ),
                  ],
                ),
                if (activeTab != 0)
                  _notesPanel(activeTab, false)
                else
                  const SizedBox.shrink(),
              ],
            ),
          ),
          if (split) ...[
            const SizedBox(width: EditorialSpacing.md),
            const VerticalDivider(width: 1),
            const SizedBox(width: EditorialSpacing.md),
            Expanded(
              flex: 3,
              child: Column(
                key: const ValueKey('workspaceSplitPanel'),
                children: [
                  Wrap(
                    spacing: EditorialSpacing.sm,
                    children: [
                      for (final (id, label) in [
                        (1, '本句單字片語'),
                        (2, '本句文法解析'),
                      ])
                        ChoiceChip(
                          label: Text(label),
                          selected: splitTab == id,
                          onSelected: (_) => onSelectSplitTab(id),
                        ),
                    ],
                  ),
                  Expanded(child: _notesPanel(splitTab, true)),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }
}
