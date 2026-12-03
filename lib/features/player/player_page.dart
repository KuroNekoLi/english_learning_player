import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../core/design_system/editorial_typography.dart';
import '../learning_content/domain/learning_playback_index.dart';
import '../../core/design_system/editorial_tokens.dart';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../features/learning/domain/learning_session.dart';
import '../../features/library/material_repository.dart';
import 'player_view_model.dart';
import 'subtitle_style.dart';
import '../dictionary/dictionary_dependencies.dart';
import '../../core/db/account_database_providers.dart';
import '../learning_content/widgets/learning_notes_page.dart';
import '../learning_content/widgets/contextual_learning_sheet.dart';
import '../learning_content/learning_playback_dependencies.dart';
import '../learning_content/domain/learning_notes.dart';
import '../learning_content/learning_content_repository.dart';
import 'widgets/subtitle_style_sheet.dart';
import 'widgets/playback_controls.dart';
import 'widgets/subtitle_empty_state.dart';
import 'widgets/subtitle_settings_sheet.dart';
import 'widgets/subtitle_toolbar.dart';
import 'widgets/subtitle_transcript.dart';

export 'widgets/subtitle_settings_sheet.dart';

final class PlayerPage extends ConsumerStatefulWidget {
  const PlayerPage({
    super.key,
    required this.material,
    this.initialCueId,
    this.autoplay = false,
  });

  final LearningMaterial material;
  final String? initialCueId;
  final bool autoplay;

  @override
  ConsumerState<PlayerPage> createState() => _PlayerPageState();
}

final class _PlayerPageState extends ConsumerState<PlayerPage>
    with WidgetsBindingObserver {
  int _tab = 0;
  bool _contextualOpen = false;
  int _noteRevision = 0;
  int _transcriptRevision = 0;
  String? _initialCueId;
  String? _documentId;
  LearningHighlight? _highlight;

  void _selectTab(
    int tab, {
    String? cueId,
    LearningHighlight? highlight,
    String? documentId,
  }) {
    if (_tab == tab && highlight == null) return;
    setState(() {
      _tab = tab;
      _initialCueId = cueId;
      _highlight = highlight;
      _documentId = documentId;
      _noteRevision++;
    });
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        unawaited(
          ref
              .read(playerViewModelProvider.notifier)
              .open(
                widget.material,
                initialCueId: widget.initialCueId,
                autoplay: widget.autoplay,
              ),
        );
      }
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.inactive ||
        state == AppLifecycleState.paused ||
        state == AppLifecycleState.detached) {
      unawaited(ref.read(playerViewModelProvider.notifier).onLifecycleExit());
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(playerViewModelProvider);
    final viewModel = ref.read(playerViewModelProvider.notifier);
    final scope = ref.watch(accountScopeProvider);
    final canStudy =
        scope.ownerId == widget.material.ownerId &&
        canOpenLearningNotes(state, widget.material.id);
    ref.listen(
      playerViewModelProvider.select(
        (s) => canOpenLearningNotes(s, widget.material.id),
      ),
      (_, allowed) {
        if (!allowed && _contextualOpen) viewModel.cancelContextualPause();
        if (!allowed && _tab != 0) _selectTab(0);
      },
    );
    ref.listen(accountScopeProvider, (_, next) {
      if (_contextualOpen) viewModel.cancelContextualPause();
      if (_tab != 0) _selectTab(0);
    });
    return CallbackShortcuts(
      bindings: _contextualOpen
          ? const {}
          : {
              const SingleActivator(LogicalKeyboardKey.space):
                  viewModel.togglePlayback,
              const SingleActivator(LogicalKeyboardKey.arrowRight):
                  viewModel.nextCue,
              const SingleActivator(LogicalKeyboardKey.arrowLeft):
                  viewModel.previousCue,
              const SingleActivator(LogicalKeyboardKey.keyA):
                  viewModel.previousCue,
              const SingleActivator(LogicalKeyboardKey.keyS): viewModel.replay,
              const SingleActivator(LogicalKeyboardKey.keyD): viewModel.nextCue,
            },
      child: Focus(
        autofocus: true,
        child: Scaffold(
          appBar: AppBar(
            toolbarHeight: 48,
            actions: [
              if (scope.ownerId == widget.material.ownerId && state.isReady)
                PopupMenuButton<String>(
                  tooltip: '更多選項',
                  onSelected: (value) {
                    if (value == 'style') {
                      unawaited(_showSubtitleStyle(context));
                      return;
                    }
                    if (!canStudy) return;
                    Navigator.of(context).push(
                      MaterialPageRoute<void>(
                        builder: (_) => LearningNotesPage(
                          request: (
                            ownerId: scope.ownerId,
                            cloudUid: scope.cloudUid,
                            materialId: widget.material.id,
                            materialTitle: widget.material.title,
                            documentId: null,
                          ),
                          initialCueId: state.learning?.currentCue?.id,
                          guardPlayer: true,
                        ),
                      ),
                    );
                  },
                  itemBuilder: (_) => [
                    const PopupMenuItem(value: 'style', child: Text('閱讀樣式')),
                    if (canStudy)
                      const PopupMenuItem(
                        value: 'study',
                        child: Text('完整教材（專注研讀）'),
                      ),
                  ],
                ),
            ],
            title: Tooltip(
              message: widget.material.title,
              excludeFromSemantics: true,
              child: Text(
                _displayTitle(widget.material.title),
                style: EditorialTypography.english(
                  context,
                  size: 18,
                  height: 1.2,
                ),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
          ),
          body: _subtitleContent(state, viewModel),
        ),
      ),
    );
  }

  Widget _subtitleContent(PlayerViewState state, PlayerViewModel viewModel) {
    if (state.isLoading || state.status == PlayerLoadStatus.idle) {
      return const Center(child: CircularProgressIndicator());
    }
    if (state.status == PlayerLoadStatus.error) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(Icons.error_outline, size: 40),
              const SizedBox(height: 12),
              Text(state.errorMessage ?? '無法開啟教材'),
              const SizedBox(height: 12),
              FilledButton.tonal(
                onPressed: () => unawaited(viewModel.open(widget.material)),
                child: const Text('重試'),
              ),
            ],
          ),
        ),
      );
    }

    final style =
        ref.watch(subtitleStyleProvider).asData?.value ?? const SubtitleStyle();
    final savedWords = style.highlightSavedWords
        ? ref.watch(savedDictionaryWordKeysProvider)
        : const <String>{};
    final scope = ref.watch(accountScopeProvider);
    final canStudy =
        scope.ownerId == widget.material.ownerId &&
        canOpenLearningNotes(state, widget.material.id);
    final activeTab = canStudy ? _tab : 0;
    final english = state.englishTrack;
    final chinese = state.subtitleTracks
        .where(
          (t) => t.isSelected && t.languageTag.toLowerCase().startsWith('zh'),
        )
        .firstOrNull;
    final indexRequest =
        english != null &&
            scope.ownerId == widget.material.ownerId &&
            state.material?.id == widget.material.id &&
            canOpenLearningNotes(state, widget.material.id)
        ? (
            ownerId: scope.ownerId,
            cloudUid: scope.cloudUid,
            materialId: widget.material.id,
            english: english,
            chinese: chinese,
          )
        : null;
    return SafeArea(
      child: Center(
        child: ConstrainedBox(
          constraints: BoxConstraints(maxWidth: EditorialSize.readerMax),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Center(
                child: Wrap(
                  alignment: WrapAlignment.center,
                  spacing: EditorialSpacing.xs,
                  children: [
                    for (final (index, label) in [
                      '逐句字幕',
                      '單字片語',
                      '文法解析',
                    ].indexed)
                      Semantics(
                        selected: activeTab == index,
                        child: TextButton(
                          key: ValueKey('workspace-tab-$index'),
                          style: TextButton.styleFrom(
                            minimumSize: const Size(44, 44),
                            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                            padding: const EdgeInsets.symmetric(
                              horizontal: 10,
                              vertical: 4,
                            ),
                            foregroundColor: activeTab == index
                                ? EditorialColors.of(context).primary
                                : Theme.of(context)
                                      .colorScheme
                                      .onSurfaceVariant,
                          ),
                          onPressed: index == 0 || canStudy
                              ? () => _selectTab(
                                  index,
                                  cueId: state.learning?.currentCue?.id,
                                )
                              : null,
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text(label),
                              const SizedBox(height: EditorialSpacing.xs),
                              Container(
                                width: 24,
                                height: 2,
                                color: activeTab == index
                                    ? EditorialColors.of(context).primary
                                    : Colors.transparent,
                              ),
                            ],
                          ),
                        ),
                      ),
                  ],
                ),
              ),
              Expanded(
                child: IndexedStack(
                  index: activeTab == 0 ? 0 : 1,
                  sizing: StackFit.expand,
                  children: [
                    Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        SubtitleToolbar(
                          showHeading: false,
                          visibility: state.normalVisibility,
                          onVisibilityChanged:
                              state.learning?.mode == LearningMode.intensive
                              ? null
                              : viewModel.setNormalVisibility,
                          onSettings: () =>
                              _showSubtitleSettings(context, viewModel),
                        ),
                        Expanded(
                          child: state.timeline == null
                              ? SubtitleEmptyState(
                                  onImport: () =>
                                      _showSubtitleSettings(context, viewModel),
                                )
                              : Center(
                                  child: ConstrainedBox(
                                    constraints: BoxConstraints(
                                      maxWidth: style.readingWidth,
                                    ),
                                    child: Consumer(
                                      builder: (context, ref, _) {
                                        final asyncIndex = indexRequest == null
                                            ? null
                                            : ref.watch(
                                                learningPlaybackIndexProvider(
                                                  indexRequest,
                                                ),
                                              );
                                        // Riverpod keeps the previous value while the
                                        // provider refreshes. Keep rendering those
                                        // highlights until the replacement index lands.
                                        final index = asyncIndex?.value;
                                        return SubtitleTranscript(
                                          key: ValueKey(
                                            '${widget.material.id}:${state.englishTrack!.id}:${state.englishTrack!.revision}:${state.subtitleTracks.length}:$_transcriptRevision',
                                          ),
                                          timeline: state.timeline!,
                                          style: style,
                                          savedWords: savedWords,
                                          learningIndex: index,
                                          followSuspended:
                                              _contextualOpen || activeTab != 0,
                                          onLearningTap:
                                              index == null ||
                                                  indexRequest == null
                                              ? null
                                              : (cueId, highlight) {
                                                  final lineIndex = state
                                                      .timeline!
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
                                                  final items = index
                                                      .itemsForCue(cueId, text);
                                                  unawaited(
                                                    _openContextual(
                                                      indexRequest,
                                                      index,
                                                      cueId,
                                                      items,
                                                      selected: highlight,
                                                    ),
                                                  );
                                                },
                                          onLearningCueTap:
                                              index == null ||
                                                  indexRequest == null
                                              ? null
                                              : (cueId, items) => unawaited(
                                                  _openContextual(
                                                    indexRequest,
                                                    index,
                                                    cueId,
                                                    items,
                                                  ),
                                                ),
                                          materialId: widget.material.id,
                                          materialTitle: widget.material.title,
                                          visibility:
                                              state
                                                  .learning
                                                  ?.subtitleVisibility ??
                                              state.normalVisibility,
                                          intensive:
                                              state.learning?.mode ==
                                              LearningMode.intensive,
                                          activeCueId:
                                              state.learning?.currentCue?.id,
                                          playing:
                                              state.playback?.playing == true,
                                          isCurrentCueBookmarked:
                                              state.isCurrentCueBookmarked,
                                          onPlayCue: viewModel.playCue,
                                          onTogglePlayback:
                                              viewModel.togglePlayback,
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
                      LearningNotesPage(
                        key: ValueKey(
                          'embedded-notes-${scope.ownerId}-${scope.cloudUid}-${widget.material.id}-$_noteRevision',
                        ),
                        request: (
                          ownerId: scope.ownerId,
                          cloudUid: scope.cloudUid,
                          materialId: widget.material.id,
                          materialTitle: widget.material.title,
                          documentId: null,
                        ),
                        embedded: true,
                        guardPlayer: true,
                        categories: activeTab == 1
                            ? const [
                                LearningNotesCategory.vocabulary,
                                LearningNotesCategory.expression,
                              ]
                            : const [
                                LearningNotesCategory.grammar,
                                LearningNotesCategory.sentenceAnalysis,
                              ],
                        initialCategory: activeTab == 1
                            ? (_highlight?.kind == LearningItemKind.expression
                                  ? LearningNotesCategory.expression
                                  : LearningNotesCategory.vocabulary)
                            : (_highlight?.kind ==
                                      LearningItemKind.sentenceAnalysis
                                  ? LearningNotesCategory.sentenceAnalysis
                                  : LearningNotesCategory.grammar),
                        initialCueId: _initialCueId,
                        initialItemId: _highlight?.itemId,
                        initialOccurrenceIndex: _highlight?.occurrenceIndex,
                        initialDocumentId: _documentId,
                        onLocated: () {
                          _transcriptRevision++;
                          _selectTab(0);
                        },
                      )
                    else
                      const SizedBox.shrink(),
                  ],
                ),
              ),
              const Divider(height: 1),
              PlaybackControls(
                state: state,
                viewModel: viewModel,
                compact: style.compactPlayer,
                onCompactChanged: (value) =>
                    unawaited(_setCompactPlayer(value)),
              ),
            ],
          ),
        ),
      ),
    );
  }

  bool _contextualAuthorized(
    LearningPlaybackRequest request,
    LearningPlaybackIndex index,
  ) {
    if (!mounted) return false;
    final current = ref.read(playerViewModelProvider);
    final scope = ref.read(accountScopeProvider);
    final chinese = current.subtitleTracks
        .where(
          (t) => t.isSelected && t.languageTag.toLowerCase().startsWith('zh'),
        )
        .firstOrNull;
    final latest = ref.read(learningPlaybackIndexProvider(request));
    return canOpenLearningNotes(current, request.materialId) &&
        current.normalVisibility != SubtitleVisibility.chineseOnly &&
        scope.ownerId == request.ownerId &&
        scope.cloudUid == request.cloudUid &&
        identical(current.englishTrack, request.english) &&
        chinese == request.chinese &&
        !latest.isLoading &&
        identical(latest.asData?.value, index);
  }

  Future<void> _openContextual(
    LearningPlaybackRequest request,
    LearningPlaybackIndex index,
    String cueId,
    List<LearningHighlight> items, {
    LearningHighlight? selected,
  }) async {
    if (_contextualOpen ||
        _tab != 0 ||
        items.isEmpty ||
        !_contextualAuthorized(request, index)) {
      return;
    }
    final vm = ref.read(playerViewModelProvider.notifier);
    setState(() => _contextualOpen = true);
    Object? token;
    LearningHighlight? full;
    var located = false;
    try {
      token = await vm.beginContextualPause();
      if (!mounted || !_contextualAuthorized(request, index)) return;
      if (token == null) {
        ScaffoldMessenger.of(context)
            .showSnackBar(const SnackBar(content: Text('目前無法暫停播放，請稍後再試。')));
        return;
      }
      await showModalBottomSheet<void>(
        context: context,
        isScrollControlled: true,
        useSafeArea: true,
        enableDrag: false,
        showDragHandle: false,
        builder: (sheetContext) => ContextualLearningSheet(
          request: (
            ownerId: request.ownerId,
            cloudUid: request.cloudUid,
            materialId: request.materialId,
            materialTitle: widget.material.title,
            documentId: null,
          ),
          indexRequest: request,
          index: index,
          cueId: cueId,
          items: List.unmodifiable(items),
          selected: selected,
          onLocated: () {
            if (!sheetContext.mounted ||
                !_contextualAuthorized(request, index)) {
              return;
            }
            located = true;
            Navigator.of(sheetContext).pop();
          },
          onOpenFull: (highlight) {
            if (!sheetContext.mounted ||
                !_contextualAuthorized(request, index)) {
              return;
            }
            full = highlight;
            Navigator.of(sheetContext).pop();
          },
        ),
      );
    } finally {
      try {
        if (token != null) {
          await vm.endContextualPause(
            token,
            authorized: () =>
                _contextualAuthorized(request, index) &&
                (ModalRoute.of(context)?.isCurrent ?? false),
          );
        }
      } catch (_) {
        if (mounted) {
          ScaffoldMessenger.of(context)
              .showSnackBar(const SnackBar(content: Text('無法恢復播放，請手動繼續。')));
        }
      }
      if (mounted) {
        final valid = _contextualAuthorized(request, index);
        setState(() {
          _contextualOpen = false;
          if (valid && located) _transcriptRevision++;
        });
        if (valid && full != null) {
          final highlight = full!;
          _selectTab(
            highlight.kind == LearningItemKind.grammar ||
                    highlight.kind == LearningItemKind.sentenceAnalysis
                ? 2
                : 1,
            cueId: cueId,
            highlight: highlight,
            documentId: index.documentId,
          );
        }
      }
    }
  }

  String _displayTitle(String title) => title
      .replaceFirst(RegExp(r'\.(m4a|mp3|wav|mp4)$', caseSensitive: false), '')
      .replaceFirst(RegExp(r'\s*\[[A-Za-z0-9_-]{11}\]$'), '')
      .replaceAll('_', ' ')
      .trim();

  Future<void> _setCompactPlayer(bool compact) async {
    final current =
        ref.read(subtitleStyleProvider).asData?.value ?? const SubtitleStyle();
    try {
      await saveSubtitleStyle(current.copyWith(compactPlayer: compact));
      if (mounted) ref.invalidate(subtitleStyleProvider);
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(const SnackBar(content: Text('無法儲存播放器設定，請重試。')));
      }
    }
  }

  Future<void> _showSubtitleStyle(BuildContext context) async {
    final initial =
        ref.read(subtitleStyleProvider).asData?.value ?? const SubtitleStyle();
    final result = await showModalBottomSheet<SubtitleStyle>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (context) => SubtitleStyleSheet(initial: initial),
    );
    if (result == null || !mounted) return;
    try {
      await saveSubtitleStyle(result);
      if (mounted) ref.invalidate(subtitleStyleProvider);
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(this.context)
            .showSnackBar(const SnackBar(content: Text('無法儲存字幕樣式，請重試。')));
      }
    }
  }

  Future<void> _showSubtitleSettings(
    BuildContext context,
    PlayerViewModel viewModel,
  ) => showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    builder: (context) => SafeArea(
      child: Padding(
        padding: EdgeInsets.only(
          bottom: MediaQuery.viewInsetsOf(context).bottom,
        ),
        child: Consumer(
          builder: (context, ref, _) {
            final settings = ref.watch(
              playerViewModelProvider.select(
                (value) => (
                  tracks: value.subtitleTracks,
                  visibility: value.normalVisibility,
                ),
              ),
            );
            return SubtitleSettingsSheet(
              tracks: settings.tracks,
              onStyle: () => _showSubtitleStyle(context),
              visibility: settings.visibility,
              onVisibilityChanged: viewModel.setNormalVisibility,
              onImport: () async {
                final source = await viewModel.pickSubtitle();
                if (source == null || !context.mounted) return;
                final imported = await viewModel.importSubtitle(source: source);
                if (!imported) {
                  if (!context.mounted) return;
                  final message = ref
                      .read(playerViewModelProvider)
                      .errorMessage;
                  if (message != null) {
                    ScaffoldMessenger.of(context)
                      ..hideCurrentSnackBar()
                      ..showSnackBar(SnackBar(content: Text(message)));
                  }
                  return;
                }
                if (context.mounted) Navigator.of(context).pop();
              },
              onSelect: (track) async {
                await viewModel.selectSubtitleTrack(track);
                if (context.mounted) Navigator.of(context).pop();
              },
              onOffsetChanged: viewModel.setSubtitleOffset,
            );
          },
        ),
      ),
    ),
  );
}
