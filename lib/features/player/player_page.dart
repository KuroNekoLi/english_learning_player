import 'dart:async';

import 'package:flutter/foundation.dart' show kDebugMode;
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/account/account_scope_providers.dart';
import '../../core/design_system/editorial_tokens.dart';
import '../../core/diagnostics/playback_diagnostics.dart';
import '../dictionary/dictionary_dependencies.dart';
import '../learning/domain/learning_session.dart';
import '../learning_content/domain/learning_content_repository.dart';
import '../learning_content/domain/learning_playback_index.dart';
import '../learning_content/learning_playback_dependencies.dart';
import '../learning_content/widgets/contextual_learning_sheet.dart';
import '../learning_content/widgets/learning_notes_page.dart';
import '../library/domain/material_repository.dart';
import 'player_view_model.dart';
import 'services/material_playback_loader.dart';
import 'subtitle_follow_controller.dart';
import 'subtitle_style.dart';
import 'widgets/playback_controls.dart';
import 'widgets/player_header_bar.dart';
import 'widgets/player_status_widgets.dart';
import 'widgets/player_transcript_workspace.dart';
import 'widgets/player_workspace_tab_bar.dart';
import 'widgets/subtitle_settings_sheet.dart';
import 'widgets/subtitle_style_sheet.dart';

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

  void _handleMenuAction(
    String value,
    PlayerViewState state,
    PlayerViewModel viewModel,
    bool canStudy,
    String ownerId,
    String cloudUid,
  ) {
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
    _followController.setSuspended(FollowSuspensionReason.learningTab, true);
    unawaited(
      Navigator.of(context)
          .push(
            MaterialPageRoute<void>(
              builder: (_) => LearningNotesPage(
                request: (
                  ownerId: ownerId,
                  cloudUid: cloudUid,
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
    final activeTab = canStudy ? _tab : 0;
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

    final style =
        ref.watch(subtitleStyleProvider).asData?.value ?? const SubtitleStyle();
    final savedWords = style.highlightSavedWords
        ? ref.watch(savedDictionaryWordKeysProvider)
        : const <String>{};
    final width = MediaQuery.sizeOf(context).width;
    final desktop = width >= EditorialSize.expanded;
    final split =
        _splitWorkspace &&
        width >= EditorialSize.readerMax &&
        canStudy &&
        activeTab == 0 &&
        !_immersive;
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
          appBar: PlayerHeaderBar(
            material: widget.material,
            state: state,
            isOwner: scope.ownerId == widget.material.ownerId,
            canStudy: canStudy,
            activeTab: _tab,
            immersive: _immersive,
            focusedReading: _focusedReading,
            splitWorkspace: _splitWorkspace,
            onToggleFocusedReading: () => setState(() {
              _focusedReading = !_focusedReading;
              if (_focusedReading) _splitWorkspace = false;
            }),
            onToggleSplitWorkspace: () {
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
            onExitImmersive: () => setState(() => _immersive = false),
            onSelectVisibility: viewModel.setNormalVisibility,
            onMenuSelected: (value) => _handleMenuAction(
              value,
              state,
              viewModel,
              canStudy,
              scope.ownerId,
              scope.cloudUid,
            ),
          ),
          body: SafeArea(
            child: Center(
              child: ConstrainedBox(
                constraints: BoxConstraints(
                  maxWidth: desktop ? double.infinity : EditorialSize.readerMax,
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (!_immersive || activeTab != 0)
                      PlayerWorkspaceTabBar(
                        desktop: desktop,
                        activeTab: activeTab,
                        canStudy: canStudy,
                        state: state,
                        followController: _followController,
                        onSelectTab: (index) => _selectTab(
                          index,
                          cueId: state.learning?.currentCue?.id,
                        ),
                        onOpenSubtitleSettings: () =>
                            unawaited(_showSubtitleSettings(context, viewModel)),
                      ),
                    Expanded(
                      child: PlayerTranscriptWorkspace(
                        material: widget.material,
                        scope: scope,
                        state: state,
                        viewModel: viewModel,
                        style: style,
                        savedWords: savedWords,
                        indexRequest: indexRequest,
                        desktop: desktop,
                        focusedReading: _focusedReading,
                        split: split,
                        activeTab: activeTab,
                        splitTab: _splitTab,
                        contextualOpen: _contextualOpen,
                        noteRevision: _noteRevision,
                        transcriptRevision: _transcriptRevision,
                        initialCueId: _initialCueId,
                        documentId: _documentId,
                        highlight: _highlight,
                        followController: _followController,
                        onOpenSubtitleSettings: () =>
                            unawaited(_showSubtitleSettings(context, viewModel)),
                        onOpenContextual: _openContextual,
                        onSelectSplitTab: (id) => setState(() => _splitTab = id),
                        onLocatedInNotes: (followCurrent) {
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
                    if (state.status == PlayerLoadStatus.error)
                      PlayerWorkspaceStatusStrip(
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
