import '../../core/design_system/editorial_components.dart';

import 'dart:async';

import 'package:flutter/foundation.dart' show kDebugMode;

import '../../core/diagnostics/playback_diagnostics.dart';

import 'package:material_ui/material_ui.dart';

import '../learning_content/domain/learning_playback_index.dart';
import '../../core/design_system/editorial_tokens.dart';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../features/learning/domain/learning_session.dart';
import '../../features/library/material_repository.dart';
import 'player_view_model.dart';
import 'subtitle_style.dart';
import 'subtitle_follow_controller.dart';
import '../dictionary/dictionary_dependencies.dart';
import '../../core/db/account_database_providers.dart';
import '../learning_content/widgets/learning_notes_page.dart';
import '../learning_content/widgets/contextual_learning_sheet.dart';
import '../learning_content/learning_playback_dependencies.dart';
import '../learning_content/domain/learning_notes.dart';
import '../learning_content/learning_content_repository.dart';
import 'widgets/subtitle_style_sheet.dart';
import 'widgets/playback_controls.dart';
import 'services/material_playback_loader.dart';
import 'widgets/subtitle_empty_state.dart';
import 'widgets/subtitle_settings_sheet.dart';
import 'widgets/subtitle_transcript.dart';

export 'widgets/subtitle_settings_sheet.dart';

final class PlayerPage extends ConsumerStatefulWidget {
  const PlayerPage({
    super.key,
    required this.material,
    this.initialCueId,
    this.initialSubtitleMs,
    this.playbackLoader,
    this.autoplay = false,
  });

  final LearningMaterial material;
  final String? initialCueId;
  final int? initialSubtitleMs;
  final MaterialPlaybackLoader? playbackLoader;
  final bool autoplay;

  @override
  ConsumerState<PlayerPage> createState() => _PlayerPageState();
}

final class _PlayerPageState extends ConsumerState<PlayerPage>
    with WidgetsBindingObserver {
  late final String _routeOwner;
  late final String _routeCloudUid;
  int _tab = 0;
  bool _contextualOpen = false;
  late final SubtitleFollowController _followController;
  bool _immersive = false;
  bool _focusedReading = false;
  bool _splitWorkspace = false;
  int _splitTab = 1;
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
    if (tab != 0) _splitWorkspace = false;
    _followController.setSuspended(
      FollowSuspensionReason.learningTab,
      tab != 0,
    );
    setState(() {
      _tab = tab;
      if (tab != 0) _immersive = false;
      _initialCueId = cueId;
      _highlight = highlight;
      _documentId = documentId;
      _noteRevision++;
    });
  }

  @override
  void initState() {
    super.initState();
    final scope = ref.read(accountScopeProvider);
    _routeOwner = scope.ownerId;
    _routeCloudUid = scope.cloudUid;
    _followController = SubtitleFollowController();
    WidgetsBinding.instance.addObserver(this);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted &&
          ref.read(accountScopeProvider).ownerId == _routeOwner &&
          ref.read(accountScopeProvider).cloudUid == _routeCloudUid) {
        unawaited(
          ref
              .read(playerViewModelProvider.notifier)
              .open(
                widget.material,
                initialCueId: widget.initialCueId,
                initialSubtitleMs: widget.initialSubtitleMs,
                playbackLoader: widget.playbackLoader,
                autoplay: widget.autoplay,
              ),
        );
      }
    });
  }

  @override
  void didUpdateWidget(covariant PlayerPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.material.id != widget.material.id ||
        oldWidget.material.ownerId != widget.material.ownerId) {
      _followController.resetForNewTarget();
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (kDebugMode) {
      PlaybackDiagnostics.eventFor(widget.material.id, 'lifecycle', {
        'state': state.name,
      });
    }
    if (state == AppLifecycleState.inactive ||
        state == AppLifecycleState.paused ||
        state == AppLifecycleState.detached) {
      _followController.setPlaying(false);
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _followController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final currentState = ref.watch(playerViewModelProvider);
    final scope = ref.watch(accountScopeProvider);
    if (scope.ownerId != _routeOwner ||
        scope.cloudUid != _routeCloudUid ||
        ref.watch(localResetGateProvider)) {
      return Scaffold(
        appBar: AppBar(title: const Text('教材已關閉')),
        body: const Center(
          child: Padding(
            padding: EdgeInsets.all(24),
            child: Text('帳號已變更，請返回教材列表。', textAlign: TextAlign.center),
          ),
        ),
      );
    }
    // A newly pushed route must never paint the previous material before
    // its post-frame open() runs.
    final state =
        currentState.material?.id == widget.material.id &&
            currentState.material?.ownerId == widget.material.ownerId
        ? currentState
        : PlayerViewState(
            status: PlayerLoadStatus.loading,
            material: widget.material,
          );
    final viewModel = ref.read(playerViewModelProvider.notifier);
    final canStudy =
        scope.ownerId == widget.material.ownerId &&
        canBrowseLearningNotes(state, widget.material.id);
    ref.listen(
      playerViewModelProvider.select(
        (s) => canOpenLearningNotes(s, widget.material.id),
      ),
      (_, allowed) {
        if (!allowed && _contextualOpen) viewModel.cancelContextualPause();
        if (!allowed &&
            _tab != 0 &&
            !canBrowseLearningNotes(
              ref.read(playerViewModelProvider),
              widget.material.id,
            )) {
          _selectTab(0);
        }
      },
    );
    ref.listen(accountScopeProvider, (_, next) {
      if (_contextualOpen) viewModel.cancelContextualPause();
      if (_tab != 0) _selectTab(0);
      _followController.resetForNewTarget();
    });
    return CallbackShortcuts(
      bindings: _contextualOpen
          ? const {}
          : {
              const SingleActivator(LogicalKeyboardKey.space):
                  viewModel.togglePlayback,
              const SingleActivator(LogicalKeyboardKey.arrowRight): () =>
                  unawaited(_runExplicitPlaybackJump(viewModel.nextCue)),
              const SingleActivator(LogicalKeyboardKey.arrowLeft): () =>
                  unawaited(_runExplicitPlaybackJump(viewModel.previousCue)),
              const SingleActivator(LogicalKeyboardKey.keyA): () =>
                  unawaited(_runExplicitPlaybackJump(viewModel.previousCue)),
              const SingleActivator(LogicalKeyboardKey.keyS): () =>
                  unawaited(_runExplicitPlaybackJump(viewModel.replay)),
              const SingleActivator(LogicalKeyboardKey.keyD): () =>
                  unawaited(_runExplicitPlaybackJump(viewModel.nextCue)),
            },
      child: Focus(
        autofocus: true,
        child: Scaffold(
          appBar: AppBar(
            leading: Navigator.of(context).canPop()
                ? IconButton(
                    tooltip: '收合播放器',
                    onPressed: () => Navigator.of(context).maybePop(),
                    icon: const Icon(Icons.keyboard_arrow_down),
                  )
                : null,
            toolbarHeight: ReadingWorkspaceSpacing.headerHeight,
            titleSpacing: EditorialSpacing.xs,
            actions: [
              if (MediaQuery.sizeOf(context).width >= EditorialSize.expanded &&
                  !_immersive) ...[
                IconButton(
                  tooltip: _focusedReading ? '寬版閱讀' : '專注閱讀',
                  onPressed: () => setState(() {
                    _focusedReading = !_focusedReading;
                    if (_focusedReading) _splitWorkspace = false;
                  }),
                  icon: Icon(
                    _focusedReading ? Icons.fullscreen : Icons.fullscreen_exit,
                  ),
                ),
                if (MediaQuery.sizeOf(context).width >=
                        EditorialSize.readerMax &&
                    canStudy)
                  IconButton(
                    tooltip: _splitWorkspace && _tab == 0 ? '單欄學習' : '雙欄學習',
                    onPressed: () {
                      if (_splitWorkspace && _tab == 0) {
                        setState(() => _splitWorkspace = false);
                      } else {
                        _selectTab(0);
                        setState(() {
                          _focusedReading = false;
                          _splitWorkspace = true;
                        });
                      }
                    },
                    icon: Icon(
                      _splitWorkspace && _tab == 0
                          ? Icons.view_agenda_outlined
                          : Icons.view_week_outlined,
                    ),
                  ),
              ],
              if (_immersive)
                IconButton(
                  tooltip: '退出沉浸閱讀',
                  onPressed: () => setState(() => _immersive = false),
                  icon: const Icon(Icons.fullscreen_exit_rounded),
                ),
              if (_tab == 0 || !canStudy)
                PopupMenuButton<SubtitleVisibility>(
                  key: const ValueKey('subtitleLanguageMenu'),
                  tooltip: '字幕語言',
                  enabled:
                      state.timeline != null &&
                      state.learning?.mode != LearningMode.intensive,
                  initialValue: state.normalVisibility,
                  onSelected: viewModel.setNormalVisibility,
                  itemBuilder: (_) => [
                    for (final option in const [
                      (SubtitleVisibility.englishOnly, '英文'),
                      (SubtitleVisibility.chineseOnly, '中文'),
                      (SubtitleVisibility.bilingual, '雙語'),
                      (SubtitleVisibility.hidden, '隱藏'),
                    ])
                      CheckedPopupMenuItem(
                        value: option.$1,
                        checked: state.normalVisibility == option.$1,
                        child: Text(option.$2),
                      ),
                  ],
                  child: Tooltip(
                    message: '字幕語言',
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(
                        minHeight: ReadingWorkspaceSpacing.touch,
                        minWidth: ReadingWorkspaceSpacing.touch,
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(switch (state.normalVisibility) {
                            SubtitleVisibility.englishOnly => '英文',
                            SubtitleVisibility.chineseOnly => '中文',
                            SubtitleVisibility.bilingual => '雙語',
                            SubtitleVisibility.hidden => '隱藏',
                          }, style: Theme.of(context).textTheme.labelMedium),
                          const Icon(Icons.expand_more, size: 16),
                        ],
                      ),
                    ),
                  ),
                ),
              if (scope.ownerId == widget.material.ownerId)
                PopupMenuButton<String>(
                  tooltip: '更多選項',
                  enabled: state.isReady,
                  onSelected: (value) {
                    if (kDebugMode && value == 'playbackDiagnostics') {
                      unawaited(_copyPlaybackDiagnostics());
                      return;
                    }
                    if (value == 'immersive') {
                      setState(() => _immersive = !_immersive);
                      return;
                    }
                    if (value == 'subtitles') {
                      unawaited(_showSubtitleSettings(context, viewModel));
                      return;
                    }
                    if (value == 'style') {
                      unawaited(_showSubtitleStyle(context));
                      return;
                    }
                    if (!canStudy) return;
                    _followController.setSuspended(
                      FollowSuspensionReason.learningTab,
                      true,
                    );
                    unawaited(
                      Navigator.of(context)
                          .push(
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
                          )
                          .whenComplete(() {
                            if (mounted) {
                              _followController.setSuspended(
                                FollowSuspensionReason.learningTab,
                                _tab != 0,
                              );
                            }
                          }),
                    );
                  },
                  itemBuilder: (_) => [
                    if (kDebugMode)
                      const PopupMenuItem(
                        value: 'playbackDiagnostics',
                        child: Text('複製播放診斷紀錄（Debug）'),
                      ),
                    if (_tab == 0)
                      PopupMenuItem(
                        value: 'immersive',
                        child: Text(_immersive ? '退出沉浸閱讀' : '沉浸閱讀'),
                      ),
                    if (_immersive)
                      const PopupMenuItem(
                        value: 'subtitles',
                        child: Text('字幕設定'),
                      ),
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
              child: EditorialMasthead(
                widget.material.sourceChannelName?.toUpperCase() ?? 'LISTEN',
                _displayTitle(widget.material.title),
              ),
            ),
          ),
          body: _subtitleContent(state, viewModel),
        ),
      ),
    );
  }

  Widget _subtitleContent(PlayerViewState state, PlayerViewModel viewModel) {
    final style =
        ref.watch(subtitleStyleProvider).asData?.value ?? const SubtitleStyle();
    final savedWords = style.highlightSavedWords
        ? ref.watch(savedDictionaryWordKeysProvider)
        : const <String>{};
    final scope = ref.watch(accountScopeProvider);
    final canStudy =
        scope.ownerId == widget.material.ownerId &&
        canBrowseLearningNotes(state, widget.material.id);
    final activeTab = canStudy ? _tab : 0;
    final width = MediaQuery.sizeOf(context).width;
    final desktop = width >= EditorialSize.expanded;
    final split =
        _splitWorkspace &&
        width >= EditorialSize.readerMax &&
        canStudy &&
        activeTab == 0 &&
        !_immersive;
    final contentWidth = desktop ? double.infinity : EditorialSize.readerMax;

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
    Widget notesPanel(int notesTab, bool followCurrent) => Column(
      children: [
        if (!state.isReady)
          const _WorkspaceStatusStrip(
            label: '目前可閱讀教材，原音控制尚未就緒',
            loading: false,
          ),
        if (state.learningSyncing)
          const _WorkspaceStatusStrip(label: '正在同步學習教材…'),
        if (state.learningSyncFailed)
          _WorkspaceStatusStrip(
            label: '教材同步暫時失敗，顯示可用的本機教材',
            loading: false,
            onRetry: () => unawaited(viewModel.retryLearning()),
          ),
        Expanded(
          child: LearningNotesPage(
            key: ValueKey(
              'embedded-notes-${scope.ownerId}-${scope.cloudUid}-${widget.material.id}-$_noteRevision-$notesTab-$followCurrent',
            ),
            request: (
              ownerId: scope.ownerId,
              cloudUid: scope.cloudUid,
              materialId: widget.material.id,
              materialTitle: widget.material.title,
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
                ? (_highlight?.kind == LearningItemKind.expression
                      ? LearningNotesCategory.expression
                      : LearningNotesCategory.vocabulary)
                : (_highlight?.kind == LearningItemKind.sentenceAnalysis
                      ? LearningNotesCategory.sentenceAnalysis
                      : LearningNotesCategory.grammar),
            initialCueId: _initialCueId,
            initialItemId: _highlight?.itemId,
            initialOccurrenceIndex: _highlight?.occurrenceIndex,
            initialDocumentId: _documentId,
            onLocated: () {
              _transcriptRevision++;
              if (followCurrent) {
                setState(() {});
                _followController.onExplicitPlaybackJump();
              } else {
                _selectTab(0);
              }
            },
          ),
        ),
      ],
    );
    return SafeArea(
      child: Center(
        child: ConstrainedBox(
          constraints: BoxConstraints(maxWidth: contentWidth),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (!_immersive || activeTab != 0)
                Align(
                  alignment: desktop ? Alignment.centerLeft : Alignment.center,
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 480),
                    child: LayoutBuilder(
                      builder: (context, constraints) {
                        final slotWidth =
                            (constraints.maxWidth -
                                (activeTab == 0
                                    ? ReadingWorkspaceSpacing.touch * 2
                                    : 0)) /
                            3;
                        final fits =
                            slotWidth >=
                            MediaQuery.textScalerOf(context).scale(52) +
                                EditorialSpacing.lg;
                        return Wrap(
                          alignment: WrapAlignment.center,
                          spacing: 0,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          children: [
                            for (final (index, label) in [
                              '逐句字幕',
                              '單字片語',
                              '文法解析',
                            ].indexed)
                              SizedBox(
                                width: fits ? slotWidth : null,
                                child: Semantics(
                                  selected: activeTab == index,
                                  child: TextButton(
                                    key: ValueKey('workspace-tab-$index'),
                                    style: TextButton.styleFrom(
                                      minimumSize: const Size(
                                        ReadingWorkspaceSpacing.touch,
                                        ReadingWorkspaceSpacing.touch,
                                      ),
                                      tapTargetSize:
                                          MaterialTapTargetSize.shrinkWrap,
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: EditorialSpacing.sm,
                                        vertical: ReadingWorkspaceSpacing.micro,
                                      ),
                                      textStyle: Theme.of(context)
                                          .textTheme
                                          .labelMedium,
                                      foregroundColor: activeTab == index
                                          ? EditorialColors.of(context).primary
                                          : Theme.of(context)
                                                .colorScheme
                                                .onSurfaceVariant,
                                    ),
                                    onPressed: index == 0 || canStudy
                                        ? () => _selectTab(
                                            index,
                                            cueId:
                                                state.learning?.currentCue?.id,
                                          )
                                        : null,
                                    child: Column(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        Text(
                                          label,
                                          style: Theme.of(context)
                                              .textTheme
                                              .labelMedium,
                                        ),
                                        const SizedBox(
                                          height: ReadingWorkspaceSpacing.micro,
                                        ),
                                        Container(
                                          width: 24,
                                          height: 2,
                                          color: activeTab == index
                                              ? EditorialColors.of(context)
                                                    .primary
                                              : Colors.transparent,
                                        ),
                                      ],
                                    ),
                                  ),
                                ),
                              ),
                            if (activeTab == 0)
                              ListenableBuilder(
                                listenable: _followController,
                                builder: (context, _) => Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Semantics(
                                      label: '字幕自動跟隨',
                                      value:
                                          _followController.policy ==
                                              FollowPolicy.disabled
                                          ? '已關閉'
                                          : _followController.isFollowing
                                          ? '跟隨中'
                                          : '自由瀏覽',
                                      toggled:
                                          _followController.shouldAutoFollow,
                                      child: IconButton(
                                        key: const ValueKey(
                                          'subtitleFollowControl',
                                        ),
                                        tooltip:
                                            _followController.policy ==
                                                FollowPolicy.disabled
                                            ? '自動跟隨已關閉，點擊定位目前字幕'
                                            : _followController.isFollowing
                                            ? '字幕跟隨中，點擊自由瀏覽'
                                            : '回到播放位置並恢復跟隨',
                                        style: IconButton.styleFrom(
                                          minimumSize: const Size(
                                            ReadingWorkspaceSpacing.touch,
                                            ReadingWorkspaceSpacing.touch,
                                          ),
                                          tapTargetSize:
                                              MaterialTapTargetSize.shrinkWrap,
                                          padding: EdgeInsets.zero,
                                          foregroundColor:
                                              _followController.shouldAutoFollow
                                              ? EditorialColors.of(context)
                                                    .primary
                                              : Theme.of(context)
                                                    .colorScheme
                                                    .onSurfaceVariant,
                                        ),
                                        iconSize: 18,
                                        onPressed: state.timeline == null
                                            ? null
                                            : () {
                                                if (_followController.policy ==
                                                    FollowPolicy.disabled) {
                                                  _followController
                                                      .locateCurrentCue();
                                                } else if (_followController
                                                    .isFollowing) {
                                                  _followController
                                                      .userStartedBrowsing();
                                                } else {
                                                  _followController
                                                      .resumeFollowing();
                                                }
                                              },
                                        icon: Icon(
                                          _followController.policy ==
                                                  FollowPolicy.disabled
                                              ? Icons.location_disabled_outlined
                                              : _followController.isFollowing
                                              ? Icons.my_location_rounded
                                              : Icons
                                                    .location_searching_rounded,
                                        ),
                                      ),
                                    ),
                                    IconButton(
                                      tooltip: '字幕設定',
                                      style: IconButton.styleFrom(
                                        minimumSize: const Size(
                                          ReadingWorkspaceSpacing.touch,
                                          ReadingWorkspaceSpacing.touch,
                                        ),
                                        tapTargetSize:
                                            MaterialTapTargetSize.shrinkWrap,
                                        padding: EdgeInsets.zero,
                                      ),
                                      iconSize: 18,
                                      onPressed:
                                          state.isReady &&
                                              !state.subtitlesPending
                                          ? () => _showSubtitleSettings(
                                              context,
                                              viewModel,
                                            )
                                          : null,
                                      icon: const Icon(
                                        Icons.closed_caption_outlined,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                          ],
                        );
                      },
                    ),
                  ),
                ),
              Expanded(
                child: Padding(
                  padding: EdgeInsets.symmetric(
                    horizontal: desktop ? EditorialSpacing.lg : 0,
                  ),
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
                                  const _WorkspaceStatusStrip(
                                    label: '字幕已就緒 · 正在準備音訊',
                                  ),
                                Expanded(
                                  child: state.timeline == null
                                      ? (state.subtitlesPending
                                            ? _SubtitlePreparationPanel(
                                                phase: state.subtitlePhase,
                                                audioReady: state.isReady,
                                              )
                                            : state.subtitlePhase ==
                                                  SubtitleLoadPhase.failed
                                            ? _SubtitlePreparationPanel(
                                                phase: state.subtitlePhase,
                                                audioReady: state.isReady,
                                                onRetry: () => unawaited(
                                                  viewModel.retrySubtitles(),
                                                ),
                                              )
                                            : SubtitleEmptyState(
                                                onImport: state.isReady
                                                    ? () =>
                                                          _showSubtitleSettings(
                                                            context,
                                                            viewModel,
                                                          )
                                                    : null,
                                              ))
                                      : Center(
                                          child: ConstrainedBox(
                                            constraints: BoxConstraints(
                                              maxWidth:
                                                  desktop && !_focusedReading
                                                  ? double.infinity
                                                  : style.readingWidth,
                                            ),
                                            child: Consumer(
                                              builder: (context, ref, _) {
                                                final asyncIndex =
                                                    indexRequest == null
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
                                                  transportReady:
                                                      state.isReady &&
                                                      state.learning != null,
                                                  followSuspended:
                                                      _contextualOpen ||
                                                      activeTab != 0,
                                                  followController:
                                                      _followController,
                                                  onLearningTap:
                                                      index == null ||
                                                          indexRequest == null
                                                      ? null
                                                      : (cueId, highlight) {
                                                          final lineIndex =
                                                              state.timeline!
                                                                  .indexOf(
                                                                    cueId,
                                                                  );
                                                          if (lineIndex ==
                                                              null) {
                                                            return;
                                                          }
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
                                                              .itemsForCue(
                                                                cueId,
                                                                text,
                                                              );
                                                          unawaited(
                                                            _openContextual(
                                                              indexRequest,
                                                              index,
                                                              cueId,
                                                              items,
                                                              selected:
                                                                  highlight,
                                                            ),
                                                          );
                                                        },
                                                  onLearningCueTap:
                                                      index == null ||
                                                          indexRequest == null
                                                      ? null
                                                      : (cueId, items) =>
                                                            unawaited(
                                                              _openContextual(
                                                                indexRequest,
                                                                index,
                                                                cueId,
                                                                items,
                                                              ),
                                                            ),
                                                  materialId:
                                                      widget.material.id,
                                                  materialTitle:
                                                      widget.material.title,
                                                  visibility:
                                                      state
                                                          .learning
                                                          ?.subtitleVisibility ??
                                                      state.normalVisibility,
                                                  intensive:
                                                      state.learning?.mode ==
                                                      LearningMode.intensive,
                                                  activeCueId: state
                                                      .learning
                                                      ?.currentCue
                                                      ?.id,
                                                  playing:
                                                      state.playback?.playing ==
                                                      true,
                                                  isCurrentCueBookmarked: state
                                                      .isCurrentCueBookmarked,
                                                  onPlayCue: viewModel.playCue,
                                                  onTogglePlayback:
                                                      viewModel.togglePlayback,
                                                  bookmarkReady:
                                                      state.bookmarkPhase !=
                                                      BookmarkLoadPhase.loading,
                                                  onBookmark:
                                                      viewModel.toggleBookmark,
                                                );
                                              },
                                            ),
                                          ),
                                        ),
                                ),
                              ],
                            ),
                            if (activeTab != 0)
                              notesPanel(activeTab, false)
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
                                      selected: _splitTab == id,
                                      onSelected: (_) =>
                                          setState(() => _splitTab = id),
                                    ),
                                ],
                              ),
                              Expanded(child: notesPanel(_splitTab, true)),
                            ],
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
              if (state.status == PlayerLoadStatus.error)
                _WorkspaceStatusStrip(
                  label: state.errorMessage ?? '音訊載入失敗，點擊播放鍵重試。',
                  loading: false,
                  error: true,
                ),
              const Divider(height: 1),
              PlaybackControls(
                state: state,
                viewModel: viewModel,
                onExplicitSeek: _followController.onExplicitPlaybackJump,
                onRetryAudio: () => unawaited(
                  viewModel.open(
                    widget.material,
                    initialCueId: widget.initialCueId,
                    initialSubtitleMs: widget.initialSubtitleMs,
                    playbackLoader: widget.playbackLoader,
                    autoplay: widget.autoplay,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _runExplicitPlaybackJump(Future<void> Function() command) async {
    await command();
    _followController.onExplicitPlaybackJump();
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
    _followController.setSuspended(
      FollowSuspensionReason.contextualLearning,
      true,
    );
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
        _followController.setSuspended(
          FollowSuspensionReason.contextualLearning,
          false,
        );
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

  Future<void> _copyPlaybackDiagnostics() async {
    if (!kDebugMode) return;
    try {
      final log = await PlaybackDiagnostics.export();
      if (!mounted) return;
      if (log.isNotEmpty) await Clipboard.setData(ClipboardData(text: log));
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(log.isEmpty ? '尚無播放診斷紀錄' : '已複製播放診斷紀錄')),
      );
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(const SnackBar(content: Text('無法複製播放診斷紀錄')));
      }
    }
  }

  String _displayTitle(String title) => title
      .replaceFirst(RegExp(r'\.(m4a|mp3|wav|mp4)$', caseSensitive: false), '')
      .replaceFirst(RegExp(r'\s*\[[A-Za-z0-9_-]{11}\]$'), '')
      .replaceAll('_', ' ')
      .trim();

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

/// Localized, truthful loading copy; no synthetic download percentage.
final class _SubtitlePreparationPanel extends StatelessWidget {
  const _SubtitlePreparationPanel({
    required this.phase,
    this.onRetry,
    required this.audioReady,
  });
  final SubtitleLoadPhase phase;
  final bool audioReady;
  final VoidCallback? onRetry;

  @override
  Widget build(BuildContext context) {
    final colors = EditorialColors.of(context);
    final theme = Theme.of(context);
    final failed = phase == SubtitleLoadPhase.failed;
    final title = switch (phase) {
      SubtitleLoadPhase.readingLocal => '正在讀取字幕…',
      SubtitleLoadPhase.checkingCloud => '正在確認雲端字幕…',
      SubtitleLoadPhase.downloading => '字幕檔下載中，請稍候…',
      SubtitleLoadPhase.failed => '字幕載入失敗',
      _ => '正在準備雙語字幕…',
    };
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(24),
        child: Semantics(
          liveRegion: true,
          child: Column(
            key: const ValueKey('subtitlePreparationPanel'),
            mainAxisSize: MainAxisSize.min,
            children: [
              DecoratedBox(
                decoration: BoxDecoration(
                  color: colors.activeSubtitle,
                  borderRadius: BorderRadius.circular(20),
                ),
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Icon(
                    failed
                        ? Icons.cloud_off_outlined
                        : Icons.closed_caption_outlined,
                    size: 28,
                    color: colors.primary,
                  ),
                ),
              ),
              const SizedBox(height: 16),
              Text(
                title,
                textAlign: TextAlign.center,
                style: theme.textTheme.titleMedium,
              ),
              const SizedBox(height: 8),
              Text(
                failed
                    ? '可重新載入字幕，音訊不受影響。'
                    : audioReady
                    ? '音訊已就緒，字幕完成後將自動顯示。'
                    : '音訊與學習教材將逐步就緒。',
                textAlign: TextAlign.center,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: colors.textSecondary,
                ),
              ),
              const SizedBox(height: 16),
              if (failed)
                OutlinedButton.icon(
                  onPressed: onRetry,
                  icon: const Icon(Icons.refresh),
                  label: const Text('重試字幕'),
                )
              else
                SizedBox(
                  width: 112,
                  child: LinearProgressIndicator(
                    minHeight: 3,
                    borderRadius: BorderRadius.circular(4),
                    semanticsLabel: title,
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

final class _WorkspaceStatusStrip extends StatelessWidget {
  const _WorkspaceStatusStrip({
    required this.label,
    this.loading = true,
    this.error = false,
    this.onRetry,
  });
  final String label;
  final bool loading, error;
  final VoidCallback? onRetry;
  @override
  Widget build(BuildContext context) {
    final colors = EditorialColors.of(context);
    return Semantics(
      liveRegion: true,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            if (loading)
              SizedBox.square(
                dimension: 12,
                child: CircularProgressIndicator(
                  strokeWidth: 1.5,
                  color: colors.primary,
                ),
              )
            else
              Icon(
                error ? Icons.error_outline : Icons.info_outline,
                size: 14,
                color: error
                    ? Theme.of(context).colorScheme.error
                    : colors.textSecondary,
              ),
            const SizedBox(width: 8),
            Flexible(
              child: Text(
                label,
                style: Theme.of(context).textTheme.bodySmall?.copyWith(
                  color: error
                      ? Theme.of(context).colorScheme.error
                      : colors.textSecondary,
                ),
                textAlign: TextAlign.center,
              ),
            ),
            if (onRetry != null)
              TextButton(onPressed: onRetry, child: const Text('重試')),
          ],
        ),
      ),
    );
  }
}
