import 'dart:async';
import 'dart:convert';

import 'package:crypto/crypto.dart';

import 'package:flutter/foundation.dart';

import '../../../core/diagnostics/playback_diagnostics.dart';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../../core/db/account_database_providers.dart';
import '../../../core/design_system/editorial_components.dart';
import '../../../core/design_system/editorial_tokens.dart';
import '../../../core/design_system/editorial_typography.dart';
import '../../dictionary/widgets/dictionary_lookup_panel.dart';
import '../../dictionary/data/dictionary_repository.dart';
import '../../dictionary/widgets/dictionary_speech_button.dart';
import '../../learning/domain/learning_session.dart';
import '../../player/player_view_model.dart';
import '../../subtitles/domain/subtitle_models.dart';
import '../domain/learning_notes.dart';
import '../domain/learning_playback_index.dart';
import '../domain/personal_learning.dart';
import '../personal_learning_view_model.dart';
import 'personal_learning_settings.dart';
import '../learning_content_repository.dart';
import '../learning_notes_view_model.dart';
import '../learning_playback_dependencies.dart';

bool canOpenLearningNotes(PlayerViewState state, String materialId) =>
    state.isReady &&
    state.material?.id == materialId &&
    state.learning?.mode != LearningMode.intensive &&
    (state.learning?.subtitleVisibility ?? state.normalVisibility) !=
        SubtitleVisibility.hidden;

/// Reading verified local notes does not require an initialized audio engine.
bool canBrowseLearningNotes(PlayerViewState state, String materialId) =>
    state.material?.id == materialId &&
    (state.isReady || state.timeline != null) &&
    state.learning?.mode != LearningMode.intensive &&
    (state.learning?.subtitleVisibility ?? state.normalVisibility) !=
        SubtitleVisibility.hidden;

/// Shared full-page or embedded learning surface. Browsing does not seek;
/// explicit original-location actions reuse the validated player command.
final class LearningNotesPage extends ConsumerStatefulWidget {
  const LearningNotesPage({
    super.key,
    required this.request,
    this.initialCueId,
    this.initialFollowCurrentCue = false,
    this.guardPlayer = false,
    this.initialCategory = LearningNotesCategory.vocabulary,
    this.initialItemId,
    this.initialOccurrenceIndex,
    this.initialDocumentId,
    this.embedded = false,
    this.categories = LearningNotesCategory.values,
    this.onLocated,
    this.contextualRequest,
    this.contextualIndex,
    this.contextualHighlights = const [],
    this.contextualScrollController,
    this.onOpenFull,
  });
  final LearningNotesRequest request;
  final String? initialCueId;
  final bool initialFollowCurrentCue;
  final bool guardPlayer;
  final LearningNotesCategory initialCategory;
  final String? initialItemId, initialDocumentId;
  final int? initialOccurrenceIndex;
  final bool embedded;
  final List<LearningNotesCategory> categories;
  final VoidCallback? onLocated;
  final LearningPlaybackRequest? contextualRequest;
  final LearningPlaybackIndex? contextualIndex;
  final List<LearningHighlight> contextualHighlights;
  final ScrollController? contextualScrollController;
  final ValueChanged<LearningHighlight>? onOpenFull;
  bool get contextual => contextualRequest != null;

  @override
  ConsumerState<LearningNotesPage> createState() => _LearningNotesPageState();
}

final class _LearningNotesPageState extends ConsumerState<LearningNotesPage> {
  late LearningNotesCategory _category = widget.initialCategory;
  bool _categoryManuallySelected = false;
  late String? _focusedItem = widget.initialItemId;
  late int? _focusedOccurrence = widget.initialOccurrenceIndex;
  LearningHighlight? get _contextualSelection => widget.contextualHighlights
      .where(
        (h) =>
            h.itemId == _focusedItem && h.occurrenceIndex == _focusedOccurrence,
      )
      .firstOrNull;
  late bool _followCurrentCue = widget.initialFollowCurrentCue;
  bool _showEmbeddedFilters = false;
  String? _expandedItem, _expandedDocument, _deepItem, _deepDocument;
  void _closeDeep() {
    if (!mounted) return;
    _cancelClip();
    setState(() {
      _deepItem = null;
      _deepDocument = null;
    });
  }

  String? _historicalId;
  LearningNotesLevel _level = LearningNotesLevel.all;
  bool _onlyInitialCue = false;
  StudyFilter _studyFilter = StudyFilter.all;
  bool _savingStudy = false;
  PersonalLearningRequest get _personalRequest =>
      personalRequest(widget.request);
  Future<void> _studyUpdate(
    LearningNotesState data,
    LearningNote note, {
    StudyStatus? status,
    bool? saved,
  }) async {
    if (_savingStudy ||
        !_allowed(ref, watch: false) ||
        !data.isCurrent ||
        _historicalId != null ||
        data.documentId == null) {
      return;
    }
    setState(() => _savingStudy = true);
    try {
      await ref
          .read(personalLearningActionsProvider)
          .update(
            _personalRequest,
            data.documentId!,
            note.id,
            status: status,
            saved: saved,
          );
    } catch (_) {
      if (mounted && _allowed(ref, watch: false)) {
        ScaffoldMessenger.of(context)
            .showSnackBar(const SnackBar(content: Text('無法儲存學習紀錄，請重試。')));
      }
    } finally {
      if (mounted) setState(() => _savingStudy = false);
    }
  }

  Future<void> _personalSettings(PersonalLearningSnapshot personal) async {
    if (!_allowed(ref, watch: false)) return;
    await showDialog<void>(
      context: context,
      builder: (context) => Consumer(
        builder: (context, ref, _) {
          if (!_allowed(ref)) {
            return const AlertDialog(content: Text('帳號或教材已變更。'));
          }
          final latest = ref
              .watch(learningNotesProvider(_request))
              .asData
              ?.value;
          final state =
              ref
                  .watch(personalLearningProvider(_personalRequest))
                  .asData
                  ?.value ??
              personal;
          return PersonalLearningSettings(
            state: state,
            unlocated: latest?.isCurrent == true && _historicalId == null
                ? state.unlocated(latest!.notes)
                : const [],
            authorized: () => mounted && _allowed(this.ref, watch: false),
            onSave: (profile) => this.ref
                .read(personalLearningActionsProvider)
                .setProfile(_personalRequest, profile),
          );
        },
      ),
    );
  }

  bool _openingDictionary = false;
  bool _loadingClip = false;
  bool _cancelledClip = false;
  PlayerViewModel? _clipPlayer;

  @override
  void dispose() {
    _cancelledClip = true;
    final player = _clipPlayer;
    if (player != null) {
      if (kDebugMode) {
        PlaybackDiagnostics.eventFor(
          widget.request.materialId,
          'cancel_requested',
          {'reason': 'page_dispose'},
        );
      }
      unawaited(player.stopLearningClip());
    }
    super.dispose();
  }

  void _cancelClip({bool resumePlaying = true, String reason = 'ui_action'}) {
    if (kDebugMode && _clipPlayer != null) {
      PlaybackDiagnostics.eventFor(
        widget.request.materialId,
        'cancel_requested',
        {'reason': reason},
      );
    }
    _cancelledClip = true;
    final player = _clipPlayer;
    if (player != null) {
      unawaited(player.stopLearningClip(resumePlaying: resumePlaying));
    }
  }

  LearningNotesRequest get _request => (
    ownerId: widget.request.ownerId,
    cloudUid: widget.request.cloudUid,
    materialId: widget.request.materialId,
    materialTitle: widget.request.materialTitle,
    documentId: _historicalId,
  );

  bool _allowed(WidgetRef ref, {bool watch = true}) {
    final scope = watch
        ? ref.watch(accountScopeProvider)
        : ref.read(accountScopeProvider);
    if (scope.ownerId != widget.request.ownerId ||
        scope.cloudUid != widget.request.cloudUid) {
      return false;
    }
    if (widget.contextual) {
      final request = widget.contextualRequest!;
      final selector = playerViewModelProvider.select(
        (s) => (
          english: s.englishTrack,
          chinese: s.subtitleTracks
              .where(
                (t) =>
                    t.isSelected &&
                    t.languageTag.toLowerCase().startsWith('zh'),
              )
              .firstOrNull,
          visibility: s.normalVisibility,
        ),
      );
      final tracks = watch ? ref.watch(selector) : ref.read(selector);
      if (!identical(tracks.english, request.english) ||
          tracks.chinese != request.chinese ||
          tracks.visibility == SubtitleVisibility.chineseOnly) {
        return false;
      }
      final index = watch
          ? ref.watch(learningPlaybackIndexProvider(request))
          : ref.read(learningPlaybackIndexProvider(request));
      if (index.isLoading ||
          index.hasError ||
          !identical(index.asData?.value, widget.contextualIndex)) {
        return false;
      }
      if (!watch) {
        final notes = ref.read(learningNotesProvider(_request));
        if (notes.isLoading ||
            notes.asData?.value.isCurrent != true ||
            notes.asData?.value.documentId != widget.initialDocumentId) {
          return false;
        }
      }
    }
    if (!widget.guardPlayer) return true;
    final selector = playerViewModelProvider.select(
      (s) =>
          s.material?.ownerId == widget.request.ownerId &&
          (widget.embedded && !widget.contextual
              ? canBrowseLearningNotes(s, widget.request.materialId)
              : canOpenLearningNotes(s, widget.request.materialId)),
    );
    return watch ? ref.watch(selector) : ref.read(selector);
  }

  @override
  Widget build(BuildContext context) {
    final allowed = _allowed(ref);
    final personal = allowed
        ? ref.watch(personalLearningProvider(_personalRequest))
        : null;
    if (widget.contextual) {
      ref.listen(learningPlaybackIndexProvider(widget.contextualRequest!), (
        _,
        next,
      ) {
        if (next.isLoading ||
            next.hasError ||
            !identical(next.asData?.value, widget.contextualIndex)) {
          ref.read(playerViewModelProvider.notifier).cancelContextualPause();
          _cancelClip(resumePlaying: false, reason: 'index_refresh_or_changed');
        }
      });
    }
    if (widget.guardPlayer) {
      ref.listen(
        playerViewModelProvider.select(
          (s) => canOpenLearningNotes(s, widget.request.materialId),
        ),
        (_, next) {
          if (!next) {
            _cancelClip(resumePlaying: false, reason: 'player_guard_changed');
          }
        },
      );
      ref.listen(accountScopeProvider, (_, next) {
        if (next.ownerId != widget.request.ownerId ||
            next.cloudUid != widget.request.cloudUid) {
          _cancelClip(resumePlaying: false, reason: 'account_changed');
        }
      });
      if (allowed) {
        ref.listen(learningNotesProvider(_request), (previous, next) {
          final invalid =
              next.isLoading ||
              next.hasError ||
              next.asData?.value.isCurrent != true ||
              (widget.contextual &&
                  next.asData?.value.documentId != widget.initialDocumentId);
          if (invalid) {
            if (widget.contextual && previous?.asData != null) {
              ref
                  .read(playerViewModelProvider.notifier)
                  .cancelContextualPause();
            }
            _cancelClip(
              resumePlaying: false,
              reason: 'notes_refresh_or_changed',
            );
          }
        });
      }
    }
    final actions = <Widget>[
      if (allowed)
        IconButton(
          tooltip: '重新載入教材',
          onPressed: () => ref.invalidate(learningNotesProvider(_request)),
          icon: const Icon(Icons.refresh),
        ),
      if (allowed && personal?.asData?.value != null)
        IconButton(
          tooltip: '個人化學習設定',
          onPressed: () {
            final notes = ref
                .read(learningNotesProvider(_request))
                .asData
                ?.value;
            if (notes != null) {
              unawaited(_personalSettings(personal!.asData!.value));
            }
          },
          icon: const Icon(Icons.tune),
        )
      else if (allowed && personal?.hasError == true)
        IconButton(
          tooltip: '重新載入個人學習資料',
          onPressed: () =>
              ref.invalidate(personalLearningProvider(_personalRequest)),
          icon: const Icon(Icons.sync_problem_outlined),
        ),
    ];
    final content = allowed
        ? ref
              .watch(learningNotesProvider(_request))
              .when(
                skipLoadingOnRefresh: !widget.contextual,
                skipLoadingOnReload: !widget.contextual,
                loading: () => const Center(
                  child: CircularProgressIndicator(semanticsLabel: '載入學習教材'),
                ),
                error: (_, _) => _message(
                  '無法載入學習教材',
                  '請重試。原始字幕與既有教材不受影響。',
                  action: TextButton(
                    onPressed: () =>
                        ref.invalidate(learningNotesProvider(_request)),
                    child: const Text('重試'),
                  ),
                ),
                data: (data) => _content(
                  data,
                  personal?.value,
                  personal?.isLoading != true && personal?.hasError != true,
                  actions: widget.embedded ? actions : const [],
                ),
              )
        : _message('目前無法檢視學習筆記', '帳號、教材或精聽模式已變更。請返回播放器。');
    if (widget.contextual) return content;
    if (widget.embedded) return content;
    return Scaffold(
      appBar: AppBar(title: const Text('學習筆記'), actions: actions),
      body: SafeArea(child: content),
    );
  }

  Widget _message(String title, String body, {Widget? action}) => Center(
    child: SingleChildScrollView(
      padding: const EdgeInsets.all(EditorialSpacing.xl),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            title,
            style: Theme.of(context).textTheme.titleMedium,
            textAlign: TextAlign.center,
          ),
          const SizedBox(height: EditorialSpacing.sm),
          Text(body, textAlign: TextAlign.center),
          ?action,
        ],
      ),
    ),
  );

  Widget _content(
    LearningNotesState data,
    PersonalLearningSnapshot? personal,
    bool personalReady, {
    List<Widget> actions = const [],
  }) {
    if (widget.contextual) {
      if (!data.isCurrent || data.documentId != widget.initialDocumentId) {
        return _message('教材已變更', '請關閉學習卡片，再由字幕重新開啟。');
      }
      return _contextualContent(data, personal, personalReady);
    }
    final showFilters = !widget.embedded || _showEmbeddedFilters;
    final liveCue = widget.guardPlayer && _followCurrentCue
        ? ref.watch(
            playerViewModelProvider.select((s) => s.learning?.currentCue?.id),
          )
        : null;
    final cueFilter = data.isCurrent && _historicalId == null
        ? (_followCurrentCue
              ? liveCue
              : (_onlyInitialCue ? widget.initialCueId : null))
        : null;
    final noCue =
        _followCurrentCue &&
        data.isCurrent &&
        _historicalId == null &&
        liveCue == null;
    final activeClip = widget.guardPlayer
        ? ref.watch(playerViewModelProvider.select((s) => s.learningClipKey))
        : null;
    final activePersonal = data.isCurrent && _historicalId == null
        ? personal
        : null;
    List<LearningNote> filtered(LearningNotesCategory category) {
      if (noCue) return const [];
      final source = data.filter(category, cueId: cueFilter, level: _level);
      if (activePersonal == null) return source;
      return activePersonal.order(
        source.where((n) => activePersonal.matches(n, _studyFilter)),
      );
    }

    final visibleCategory =
        widget.initialFollowCurrentCue &&
            _followCurrentCue &&
            !_categoryManuallySelected &&
            filtered(_category).isEmpty
        ? widget.categories
                  .where((category) => filtered(category).isNotEmpty)
                  .firstOrNull ??
              _category
        : _category;
    final allNotes = filtered(visibleCategory);
    final focusedId =
        data.documentId == widget.initialDocumentId && data.isCurrent
        ? _focusedItem
        : null;
    final focusedOnly =
        widget.embedded &&
        focusedId != null &&
        allNotes.any((note) => note.id == focusedId);
    final notes = focusedOnly
        ? allNotes.where((note) => note.id == focusedId).toList()
        : focusedId == null
        ? allNotes
        : [
            ...allNotes.where((n) => n.id == focusedId),
            ...allNotes.where((n) => n.id != focusedId),
          ];
    final lessonVocabularyCategory =
        widget.embedded &&
            _followCurrentCue &&
            data.isCurrent &&
            _historicalId == null &&
            (cueFilter != null || noCue) &&
            notes.isEmpty &&
            _level == LearningNotesLevel.all &&
            _studyFilter == StudyFilter.all
        ? widget.categories
              .where(
                (category) =>
                    (category == LearningNotesCategory.vocabulary ||
                        category == LearningNotesCategory.expression) &&
                    data.filter(category).isNotEmpty,
              )
              .firstOrNull
        : null;
    int count(LearningNotesCategory category) => filtered(category).length;
    final deep = _deepDocument == data.documentId
        ? data.notes
              .where((n) => n.id == _deepItem && n.category == visibleCategory)
              .firstOrNull
        : null;
    final list = Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(
          maxWidth: EditorialSize.readerDefault,
        ),
        child: ListView.builder(
          key: ValueKey(
            'learning-notes-${data.documentId}-${visibleCategory.name}-$cueFilter-${_level.name}-${_studyFilter.name}-$focusedOnly',
          ),
          padding: const EdgeInsets.only(bottom: EditorialSpacing.xxl),
          itemCount: 1 + notes.length,
          findChildIndexCallback: (key) {
            final index = notes.indexWhere((n) => ValueKey(n.id) == key);
            return index < 0 ? null : index + 1;
          },
          itemBuilder: (context, index) {
            if (index == 0) {
              if (focusedOnly) {
                return Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: EditorialSpacing.lg,
                  ),
                  child: Wrap(
                    alignment: WrapAlignment.spaceBetween,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      Text(
                        '本句學習重點',
                        style: Theme.of(context).textTheme.titleMedium,
                      ),
                      TextButton(
                        onPressed: () => setState(() => _focusedItem = null),
                        child: const Text('查看完整分類'),
                      ),
                    ],
                  ),
                );
              }
              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (!widget.embedded)
                    EditorialPageHeading(
                      eyebrow: 'LEARNING NOTES',
                      title: widget.request.materialTitle,
                      subtitle: 'AI 輔助解說 · CEFR 為估計等級',
                    ),
                  Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: EditorialSpacing.lg,
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        if ((showFilters || _historicalId != null) &&
                            data.history.isNotEmpty)
                          Wrap(
                            crossAxisAlignment: WrapCrossAlignment.center,
                            spacing: EditorialSpacing.sm,
                            children: [
                              Text(_historicalId == null ? '目前版本' : '歷史版本預覽'),
                              TextButton.icon(
                                onPressed: () => _chooseVersion(data.history),
                                icon: const Icon(Icons.history),
                                label: Text('歷史版本 (${data.history.length})'),
                              ),
                              if (_historicalId != null)
                                TextButton(
                                  onPressed: () => setState(() {
                                    _historicalId = null;
                                    _onlyInitialCue = false;
                                  }),
                                  child: const Text('回到目前版本'),
                                ),
                            ],
                          ),
                        if (data.pendingCount > 0)
                          _notice('有 ${data.pendingCount} 份教材等待字幕匹配，尚未可用。'),
                        if (data.availability != null && !data.isCurrent)
                          _notice(_availabilityLabel(data.availability!)),
                        if (data.availability == null && data.pendingCount == 0)
                          _notice(
                            '尚未匯入學習教材。請匯入與音訊同名的 .learning.json，或同步已生成的教材。',
                          ),
                        if (widget.embedded)
                          _categoryBar(
                            context,
                            count,
                            actions,
                            selectedCategory: visibleCategory,
                            hasCategories:
                                data.availability != null &&
                                data.availability !=
                                    LearningAvailability.invalid,
                          )
                        else if (data.availability != null &&
                            data.availability != LearningAvailability.invalid)
                          _categoryBar(
                            context,
                            count,
                            const [],
                            selectedCategory: visibleCategory,
                            hasCategories: true,
                          ),
                        if (showFilters &&
                            data.availability != null &&
                            data.availability != LearningAvailability.invalid)
                          Wrap(
                            spacing: EditorialSpacing.sm,
                            crossAxisAlignment: WrapCrossAlignment.center,
                            children: [
                              const Text('難度（估計）'),
                              DropdownButton<LearningNotesLevel>(
                                key: const ValueKey('learning-level-filter'),
                                value: _level,
                                items: [
                                  for (final level in LearningNotesLevel.values)
                                    DropdownMenuItem(
                                      value: level,
                                      child: Text(switch (level) {
                                        LearningNotesLevel.all => '全部等級',
                                        LearningNotesLevel.unknown => '未分級',
                                        _ => level.name.toUpperCase(),
                                      }),
                                    ),
                                ],
                                onChanged: (level) {
                                  if (level != null) {
                                    setState(() => _level = level);
                                  }
                                },
                              ),
                            ],
                          ),
                        if (showFilters && activePersonal != null) ...[
                          Wrap(
                            spacing: EditorialSpacing.sm,
                            crossAxisAlignment: WrapCrossAlignment.center,
                            children: [
                              Text(
                                activePersonal.profile.level == null
                                    ? '我的程度：未設定'
                                    : '我的程度：${activePersonal.profile.level!.name.toUpperCase()}',
                              ),
                              if (activePersonal.profile.recommended)
                                const Text('推薦排序'),
                              DropdownButton<StudyFilter>(
                                key: const ValueKey('learning-study-filter'),
                                value: _studyFilter,
                                items: [
                                  for (final filter in StudyFilter.values)
                                    DropdownMenuItem(
                                      value: filter,
                                      child: Text(switch (filter) {
                                        StudyFilter.all => '全部狀態',
                                        StudyFilter.saved => '已收藏（非單字）',
                                        StudyFilter.unseen => '未學習',
                                        StudyFilter.learning => '學習中',
                                        StudyFilter.review => '待複習',
                                        StudyFilter.mastered => '已掌握',
                                      }),
                                    ),
                                ],
                                onChanged: (filter) {
                                  if (filter != null) {
                                    setState(() => _studyFilter = filter);
                                  }
                                },
                              ),
                            ],
                          ),
                          if (activePersonal.unlocated(data.notes).isNotEmpty)
                            TextButton(
                              onPressed: personalReady
                                  ? () => _personalSettings(activePersonal)
                                  : null,
                              child: Text(
                                '有 ${activePersonal.unlocated(data.notes).length} 項學習紀錄待定位',
                              ),
                            ),
                          Padding(
                            padding: const EdgeInsets.only(
                              bottom: EditorialSpacing.xs,
                            ),
                            child: Text(
                              '已掌握 ${data.notes.where((n) => activePersonal.statusOf(n.id) == StudyStatus.mastered).length}/${data.notes.length} · 待複習 ${data.notes.where((n) => activePersonal.statusOf(n.id) == StudyStatus.review).length}',
                              style: Theme.of(context).textTheme.bodySmall,
                            ),
                          ),
                          if (!activePersonal.canEdit) const Text('個人學習紀錄：唯讀'),
                        ],
                        if ((showFilters || _onlyInitialCue) &&
                            data.isCurrent &&
                            widget.initialCueId != null &&
                            _historicalId == null)
                          FilterChip(
                            label: const Text('開啟筆記時的字幕'),
                            selected: _onlyInitialCue,
                            onSelected: (v) => setState(() {
                              _onlyInitialCue = v;
                              _followCurrentCue = false;
                              _focusedItem = null;
                            }),
                          ),
                        if ((showFilters || _followCurrentCue) &&
                            widget.guardPlayer &&
                            data.isCurrent &&
                            _historicalId == null)
                          FilterChip(
                            label: const Text('跟隨目前播放字幕'),
                            selected: _followCurrentCue,
                            onSelected: (v) => setState(() {
                              _followCurrentCue = v;
                              _onlyInitialCue = false;
                              _focusedItem = null;
                            }),
                          ),
                        if (!showFilters &&
                            (_level != LearningNotesLevel.all ||
                                _studyFilter != StudyFilter.all))
                          _notice('已套用篩選條件'),
                        if (notes.isEmpty &&
                            data.availability != null &&
                            data.availability != LearningAvailability.invalid)
                          _notice(
                            activePersonal != null &&
                                    _studyFilter != StudyFilter.all
                                ? '沒有符合學習狀態篩選的重點。'
                                : _level != LearningNotesLevel.all
                                ? '沒有符合難度篩選的學習重點。'
                                : cueFilter == null && !noCue
                                ? '此分類尚無學習重點。'
                                : '這段字幕沒有此類學習重點。',
                          ),
                        if (lessonVocabularyCategory != null)
                          TextButton(
                            onPressed: () => setState(() {
                              _followCurrentCue = false;
                              _onlyInitialCue = false;
                              _focusedItem = null;
                              _category = lessonVocabularyCategory;
                              _categoryManuallySelected = true;
                            }),
                            child: const Text('看本課單字片語'),
                          ),
                      ],
                    ),
                  ),
                  const Divider(),
                ],
              );
            }
            final note = notes[index - 1];
            return _noteTile(
              data,
              note,
              activePersonal,
              personalReady,
              focusedId: focusedId,
              activeClip: activeClip,
              deep: focusedOnly,
            );
          },
        ),
      ),
    );
    if (focusedOnly) return list;
    // Keep the virtualized list mounted, including its scroll position and
    // single expanded row. The hidden layer is excluded from hit testing and semantics.
    return PopScope(
      canPop: deep == null,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && deep != null) _closeDeep();
      },
      child: Stack(
        fit: StackFit.expand,
        children: [
          Offstage(
            offstage: deep != null,
            child: ExcludeFocus(
              excluding: deep != null,
              child: TickerMode(enabled: deep == null, child: list),
            ),
          ),
          if (deep != null)
            Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: EditorialSpacing.md,
                  ),
                  child: Wrap(
                    alignment: WrapAlignment.spaceBetween,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      TextButton.icon(
                        onPressed: _closeDeep,
                        icon: const Icon(Icons.arrow_back),
                        label: const Text('返回教材列表'),
                      ),
                      Text(
                        '完整解析',
                        style: Theme.of(context).textTheme.labelMedium,
                      ),
                    ],
                  ),
                ),
                const Divider(height: 1),
                Expanded(
                  child: Center(
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 720),
                      child: ListView(
                        key: ValueKey(
                          'deep-study-${data.documentId}-${deep.id}',
                        ),
                        padding: const EdgeInsets.only(
                          bottom: EditorialSpacing.xxl,
                        ),
                        children: [
                          if (!data.isCurrent || _historicalId != null)
                            Padding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 16,
                              ),
                              child: _notice(
                                _historicalId != null
                                    ? '歷史版本預覽'
                                    : _availabilityLabel(data.availability!),
                              ),
                            ),
                          _noteTile(
                            data,
                            deep,
                            activePersonal,
                            personalReady,
                            focusedId: focusedId,
                            activeClip: activeClip,
                            deep: true,
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ],
            ),
        ],
      ),
    );
  }

  Widget _categoryBar(
    BuildContext context,
    int Function(LearningNotesCategory) count,
    List<Widget> actions, {
    required bool hasCategories,
    required LearningNotesCategory selectedCategory,
  }) {
    final colors = EditorialColors.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Wrap(
        spacing: 2,
        runSpacing: 2,
        alignment: WrapAlignment.start,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          if (hasCategories)
            for (final category in widget.categories)
              Semantics(
                selected: selectedCategory == category,
                child: TextButton(
                  onPressed: () => setState(() {
                    _category = category;
                    _categoryManuallySelected = true;
                    _focusedItem = null;
                  }),
                  style: TextButton.styleFrom(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 4,
                    ),
                    backgroundColor: selectedCategory == category
                        ? colors.activeSubtitle
                        : Colors.transparent,
                    foregroundColor: selectedCategory == category
                        ? colors.primary
                        : colors.textSecondary,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(8),
                    ),
                  ),
                  child: Text(
                    '${switch (category) {
                      LearningNotesCategory.vocabulary => '單字',
                      LearningNotesCategory.expression => '片語',
                      LearningNotesCategory.grammar => '文法',
                      LearningNotesCategory.sentenceAnalysis => '長難句',
                    }} (${count(category)})',
                  ),
                ),
              ),
          if (widget.embedded)
            IconButton(
              tooltip: _showEmbeddedFilters ? '收合篩選' : '篩選',
              onPressed: () => setState(() {
                _focusedItem = null;
                _showEmbeddedFilters = !_showEmbeddedFilters;
              }),
              icon: Icon(
                _showEmbeddedFilters ? Icons.expand_less : Icons.filter_list,
              ),
            ),
          if (actions.isNotEmpty)
            PopupMenuButton<int>(
              tooltip: '教材工具',
              icon: const Icon(Icons.more_horiz),
              onSelected: (i) => (actions[i] as IconButton).onPressed?.call(),
              itemBuilder: (_) => [
                for (final (i, action) in actions.indexed)
                  PopupMenuItem(
                    value: i,
                    child: Text((action as IconButton).tooltip ?? '教材工具'),
                  ),
              ],
            ),
        ],
      ),
    );
  }

  Widget _noteTile(
    LearningNotesState data,
    LearningNote note,
    PersonalLearningSnapshot? activePersonal,
    bool personalReady, {
    required String? focusedId,
    required String? activeClip,
    bool deep = false,
  }) {
    final transportAvailable =
        !widget.guardPlayer ||
        ref.watch(
          playerViewModelProvider.select(
            (s) => canOpenLearningNotes(s, widget.request.materialId),
          ),
        );
    final expanded =
        _expandedDocument == data.documentId && _expandedItem == note.id;
    return _LearningNoteTile(
      key: deep && _deepItem == note.id
          ? ValueKey('deep-${note.id}')
          : ValueKey(note.id),
      contextual: widget.contextual,
      transportAvailable: transportAvailable,
      deep: deep,
      expanded: expanded,
      onToggle: () => setState(() {
        _expandedDocument = data.documentId;
        _expandedItem = expanded ? null : note.id;
        if (focusedId == note.id) _focusedItem = null;
      }),
      onDeep: () {
        if (!_allowed(ref, watch: false)) return;
        final latest = ref.read(learningNotesProvider(_request)).asData?.value;
        if (latest?.documentId != data.documentId) return;
        setState(() {
          _deepDocument = data.documentId;
          _deepItem = note.id;
        });
      },
      note: note,
      studyStatus: activePersonal?.statusOf(note.id),
      studySaved: activePersonal?.saved(note.id) ?? false,
      studyEnabled:
          activePersonal?.canEdit == true && !_savingStudy && personalReady,
      onStudy: activePersonal?.canEdit == true
          ? (status) => _studyUpdate(data, note, status: status)
          : null,
      onSaveStudy:
          activePersonal?.canEdit == true &&
              note.category != LearningNotesCategory.vocabulary
          ? () =>
                _studyUpdate(data, note, saved: !activePersonal!.saved(note.id))
          : null,
      initiallyExpanded: focusedId == note.id,
      focusedOccurrence: focusedId == note.id ? _focusedOccurrence : null,
      activeClipKey: activeClip,
      clipEnabled: !_loadingClip,
      onClip:
          transportAvailable &&
              widget.guardPlayer &&
              data.isCurrent &&
              _historicalId == null &&
              data.documentId != null
          ? (occurrence) => _playOriginal(data, note, occurrence)
          : null,
      onLocate:
          transportAvailable &&
              widget.onLocated != null &&
              widget.guardPlayer &&
              data.isCurrent &&
              _historicalId == null &&
              data.documentId != null
          ? (occurrence) => _locateOriginal(data, note, occurrence)
          : null,
      dictionaryEnabled: !_openingDictionary,
      onDictionary:
          note.lemma == null || normalizeDictionaryWord(note.lemma!).isEmpty
          ? null
          : (occurrence) => _dictionary(data, note, occurrence),
    );
  }

  Widget _contextualContent(
    LearningNotesState data,
    PersonalLearningSnapshot? personal,
    bool personalReady,
  ) {
    final available = <(LearningHighlight, LearningNote)>[
      for (final h in widget.contextualHighlights)
        for (final note in data.notes)
          if (note.id == h.itemId &&
              h.occurrenceIndex >= 0 &&
              h.occurrenceIndex < note.contexts.length &&
              note.contexts[h.occurrenceIndex].cueIds.contains(
                widget.initialCueId,
              ))
            (h, note),
    ];
    final selected = available
        .where(
          (entry) =>
              entry.$1.itemId == _focusedItem &&
              entry.$1.occurrenceIndex == _focusedOccurrence,
        )
        .firstOrNull;
    final activeClip = ref.watch(
      playerViewModelProvider.select((s) => s.learningClipKey),
    );
    if (available.isEmpty || (_focusedItem != null && selected == null)) {
      return _message('無法定位本句教材', '請關閉學習卡片，再由字幕重新開啟。');
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: EditorialSpacing.lg),
          child: Wrap(
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Text(
                '本句學習重點 · ${available.map((e) => e.$2.id).toSet().length} 項',
                style: Theme.of(context).textTheme.titleSmall,
              ),
              if (selected != null)
                TextButton(
                  onPressed: activeClip != null || _loadingClip
                      ? null
                      : () {
                          setState(() {
                            _focusedItem = null;
                            _focusedOccurrence = null;
                          });
                        },
                  child: const Text('本句全部教材'),
                ),
            ],
          ),
        ),
        Expanded(
          child: ListView(
            key: ValueKey('contextual-notes-$_focusedItem-$_focusedOccurrence'),
            controller: widget.contextualScrollController,
            physics: const AlwaysScrollableScrollPhysics(),
            padding: const EdgeInsets.only(bottom: EditorialSpacing.lg),
            children: [
              if (selected == null) ...[
                Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: EditorialSpacing.lg,
                    vertical: EditorialSpacing.sm,
                  ),
                  child: Text(
                    widget.contextualRequest!.english.cues
                        .firstWhere((cue) => cue.id == widget.initialCueId)
                        .text,
                    style: EditorialTypography.english(context, size: 16),
                    maxLines: 3,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                const Divider(),
                for (final (h, note) in available)
                  ListTile(
                    key: ValueKey(
                      'contextual-item-${h.itemId}-${h.occurrenceIndex}',
                    ),
                    title: Text(switch (note.category) {
                      LearningNotesCategory.grammar => '文法：${note.displayText}',
                      LearningNotesCategory.sentenceAnalysis =>
                        '長難句：${note.displayText}',
                      _ => note.displayText,
                    }),
                    subtitle: Text(
                      note.meaning,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                    trailing: const Icon(Icons.chevron_right),
                    onTap: () => setState(() {
                      _focusedItem = h.itemId;
                      _focusedOccurrence = h.occurrenceIndex;
                    }),
                  ),
              ] else
                _noteTile(
                  data,
                  selected.$2,
                  personal,
                  personalReady,
                  focusedId: selected.$2.id,
                  activeClip: activeClip,
                ),
            ],
          ),
        ),
        if (selected != null && widget.onOpenFull != null)
          Padding(
            padding: const EdgeInsets.symmetric(
              horizontal: EditorialSpacing.lg,
            ),
            child: OutlinedButton(
              onPressed:
                  activeClip != null || _loadingClip || _openingDictionary
                  ? null
                  : () {
                      if (_allowed(ref, watch: false) &&
                          _contextualSelection != null) {
                        widget.onOpenFull!(_contextualSelection!);
                      }
                    },
              child: const Text('查看完整解析'),
            ),
          ),
      ],
    );
  }

  Widget _notice(String text) => Padding(
    padding: const EdgeInsets.symmetric(vertical: EditorialSpacing.sm),
    child: Text(text, style: Theme.of(context).textTheme.bodyMedium),
  );

  String _availabilityLabel(LearningAvailability availability) =>
      switch (availability) {
        LearningAvailability.current => '教材已驗證。',
        LearningAvailability.realign => '字幕時間已變更。以下為舊版教材，原句定位已停用。',
        LearningAvailability.regenerate => '英文字幕已變更。以下為舊版教材，需重新生成。',
        LearningAvailability.translationChanged => '中文字幕已變更。以下為舊版教材，需重新驗證。',
        LearningAvailability.missingSubtitle => '缺少對應字幕。以下為舊版教材，原句定位已停用。',
        LearningAvailability.invalid => '教材資料無效，請重新匯入或同步。',
      };

  Future<void> _chooseVersion(List<LearningRevision> history) async {
    final selected = await showDialog<String>(
      context: context,
      builder: (context) => Consumer(
        builder: (context, ref, _) {
          if (!_allowed(ref)) {
            return const AlertDialog(content: Text('帳號或教材已變更。'));
          }
          return AlertDialog(
            title: const Text('預覽歷史版本'),
            content: SizedBox(
              width: EditorialSize.readerMin,
              height: MediaQuery.sizeOf(context).height * 0.4,
              child: ListView.builder(
                shrinkWrap: true,
                itemCount: history.length,
                itemBuilder: (context, index) {
                  final version = history[index];
                  return ListTile(
                    title: Text('版本 ${version.documentId.substring(0, 8)}'),
                    subtitle: Text(
                      DateTime.fromMillisecondsSinceEpoch(version.importedAtMs)
                          .toLocal()
                          .toString()
                          .split('.')
                          .first,
                    ),
                    trailing: version.isSelected
                        ? const Icon(Icons.check, semanticLabel: '目前版本')
                        : null,
                    onTap: () => Navigator.pop(context, version.documentId),
                  );
                },
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context),
                child: const Text('取消'),
              ),
            ],
          );
        },
      ),
    );
    if (selected == null || !mounted || !_allowed(ref, watch: false)) return;
    _cancelClip();
    setState(() {
      _deepItem = null;
      _deepDocument = null;
      _expandedItem = null;
      _historicalId = selected;
      _onlyInitialCue = false;
    });
  }

  Future<void> _locateOriginal(
    LearningNotesState data,
    LearningNote note,
    int index,
  ) async {
    if (!canOpenLearningNotes(
          ref.read(playerViewModelProvider),
          widget.request.materialId,
        ) ||
        _loadingClip ||
        _clipPlayer != null ||
        !_allowed(ref, watch: false) ||
        !data.isCurrent ||
        _historicalId != null) {
      return;
    }
    final current = ref.read(playerViewModelProvider);
    final english = current.englishTrack;
    if (english == null) return;
    SubtitleTrack? selectedChinese(PlayerViewState state) => state
        .subtitleTracks
        .where(
          (t) => t.isSelected && t.languageTag.toLowerCase().startsWith('zh'),
        )
        .firstOrNull;
    final chinese = selectedChinese(current);
    final request = (
      ownerId: widget.request.ownerId,
      cloudUid: widget.request.cloudUid,
      materialId: widget.request.materialId,
      english: english,
      chinese: chinese,
    );
    bool authorized() {
      if (!mounted || !_allowed(ref, watch: false) || _historicalId != null) {
        return false;
      }
      final latest = ref.read(playerViewModelProvider);
      final notes = ref.read(learningNotesProvider(_request));
      return identical(latest.englishTrack, english) &&
          selectedChinese(latest) == chinese &&
          !notes.isLoading &&
          notes.asData?.value.isCurrent == true &&
          notes.asData?.value.documentId == data.documentId;
    }

    setState(() => _loadingClip = true);
    try {
      final range = await ref.read(learningClipRangeProvider)(
        request,
        data.documentId!,
        note.id,
        index,
        current.playback?.durationMs,
      );
      if (!mounted || !authorized()) return;
      if (range == null) {
        ScaffoldMessenger.of(context)
            .showSnackBar(const SnackBar(content: Text('字幕或教材已變更，無法定位原句。')));
        return;
      }
      await ref
          .read(playerViewModelProvider.notifier)
          .seekTo(range.startMs, preserveContextualPause: widget.contextual);
      if (!mounted || !authorized()) return;
      if (ref.read(playerViewModelProvider).errorMessage != null) {
        ScaffoldMessenger.of(context)
            .showSnackBar(const SnackBar(content: Text('無法定位原句，請重試。')));
        return;
      }
      widget.onLocated?.call();
    } catch (_) {
      if (mounted && authorized()) {
        ScaffoldMessenger.of(context)
            .showSnackBar(const SnackBar(content: Text('無法定位原句，請重試。')));
      }
    } finally {
      if (mounted) setState(() => _loadingClip = false);
    }
  }

  Future<void> _playOriginal(
    LearningNotesState data,
    LearningNote note,
    int index,
  ) async {
    final trace = kDebugMode
        ? PlaybackDiagnostics.begin(
            materialId: widget.request.materialId,
            title: widget.request.materialTitle,
            word: note.displayText,
            category: note.category.name,
            occurrence: index,
            surface: widget.contextual ? 'contextual' : 'learning_notes',
          )
        : null;
    try {
      await _playOriginalImpl(data, note, index, trace);
    } finally {
      if (kDebugMode) trace?.close();
    }
  }

  Future<void> _playOriginalImpl(
    LearningNotesState data,
    LearningNote note,
    int index,
    PlaybackTrace? trace,
  ) async {
    if (!mounted ||
        !canOpenLearningNotes(
          ref.read(playerViewModelProvider),
          widget.request.materialId,
        ) ||
        !_allowed(ref, watch: false) ||
        !data.isCurrent ||
        _historicalId != null) {
      if (kDebugMode) trace?.event('rejected', {'reason': 'ui_guard'});
      return;
    }
    final player = ref.read(playerViewModelProvider.notifier);
    final current = ref.read(playerViewModelProvider);
    if (current.learningClipKey != null) {
      _cancelledClip = true;
      if (kDebugMode) {
        trace?.event('rejected', {'reason': 'toggle_stop'});
        PlaybackDiagnostics.eventFor(
          widget.request.materialId,
          'cancel_requested',
          {'reason': 'toggle_stop'},
        );
      }
      await player.stopLearningClip();
      return;
    }
    if (_loadingClip || _clipPlayer != null) {
      if (kDebugMode) trace?.event('rejected', {'reason': 'busy'});
      return;
    }
    final english = current.englishTrack;
    if (english == null) {
      if (kDebugMode) trace?.event('rejected', {'reason': 'missing_english'});
      return;
    }
    if (kDebugMode) {
      trace?.attach();
      trace?.event('resolve_start', {
        'trackRevision': english.revision,
        'documentFingerprint': sha256
            .convert(utf8.encode(data.documentId ?? ''))
            .toString(),
        'offsetMs': english.offsetMs,
      });
      if (current.playback case final snapshot?) {
        trace?.snapshot('before_resolve', snapshot);
      }
    }
    final chinese = current.subtitleTracks
        .where(
          (t) => t.isSelected && t.languageTag.toLowerCase().startsWith('zh'),
        )
        .firstOrNull;
    final request = (
      ownerId: widget.request.ownerId,
      cloudUid: widget.request.cloudUid,
      materialId: widget.request.materialId,
      english: english,
      chinese: chinese,
    );
    final key = clipKey(note.id, index);
    _cancelledClip = false;
    _clipPlayer = player;
    setState(() => _loadingClip = true);
    bool authorized() =>
        mounted &&
        !_cancelledClip &&
        _allowed(ref, watch: false) &&
        _historicalId == null &&
        identical(ref.read(playerViewModelProvider).englishTrack, english) &&
        ref.read(learningNotesProvider(_request)).isLoading == false &&
        ref.read(learningNotesProvider(_request)).asData?.value.documentId ==
            data.documentId;
    try {
      final range = await ref.read(learningClipRangeProvider)(
        request,
        data.documentId!,
        note.id,
        index,
        current.playback?.durationMs,
      );
      if (!mounted || !authorized()) {
        if (kDebugMode) {
          trace?.event('rejected', {'reason': 'authorization_after_range'});
        }
        return;
      }
      if (range == null) {
        if (kDebugMode) {
          trace?.event('rejected', {'reason': 'range_unavailable'});
        }
        ScaffoldMessenger.of(context)
            .showSnackBar(const SnackBar(content: Text('字幕或教材已變更，無法播放原音。')));
        return;
      }
      if (kDebugMode) {
        trace?.event('range_resolved', {
          'startMs': range.startMs,
          'endMs': range.endMs,
        });
      }
      final task = player.playLearningClip(
        request.materialId,
        key,
        range,
        authorized: authorized,
        diagnostics: trace,
      );
      if (mounted) setState(() => _loadingClip = false);
      final played = await task;
      if (kDebugMode) trace?.event('ui_result', {'success': played});
      if (mounted && !played && authorized()) {
        ScaffoldMessenger.of(context)
            .showSnackBar(const SnackBar(content: Text('原音片段未完成播放。')));
      }
    } catch (error) {
      if (kDebugMode) {
        trace?.event('ui_error', {'type': error.runtimeType.toString()});
      }
      if (mounted && authorized()) {
        ScaffoldMessenger.of(context)
            .showSnackBar(const SnackBar(content: Text('無法播放原音片段。')));
      }
    } finally {
      _clipPlayer = null;
      if (mounted) setState(() => _loadingClip = false);
    }
  }

  Future<void> _dictionary(
    LearningNotesState data,
    LearningNote note,
    int index,
  ) async {
    if (_openingDictionary || !_allowed(ref, watch: false)) return;
    final request = (
      ownerId: widget.request.ownerId,
      cloudUid: widget.request.cloudUid,
      materialId: widget.request.materialId,
      materialTitle: widget.request.materialTitle,
      documentId: data.documentId,
    );
    setState(() => _openingDictionary = true);
    try {
      _cancelledClip = true;
      if (kDebugMode && _clipPlayer != null) {
        PlaybackDiagnostics.eventFor(
          widget.request.materialId,
          'cancel_requested',
          {'reason': 'dictionary_open'},
        );
      }
      await _clipPlayer?.stopLearningClip(resumePlaying: false);
      if (!mounted || !_allowed(ref, watch: false)) return;
      final original =
          _historicalId != null ||
              !data.isCurrent ||
              (widget.guardPlayer &&
                  !canOpenLearningNotes(
                    ref.read(playerViewModelProvider),
                    widget.request.materialId,
                  ))
          ? null
          : await ref.read(learningDictionaryContextProvider)(
              request,
              note.id,
              index,
            );
      if (!mounted || !_allowed(ref, watch: false)) return;
      await showModalBottomSheet<void>(
        context: context,
        isScrollControlled: true,
        showDragHandle: true,
        builder: (context) => Consumer(
          builder: (context, ref, _) {
            if (!_allowed(ref)) return const SafeArea(child: Text('帳號或教材已變更。'));
            return SafeArea(
              child: FractionallySizedBox(
                heightFactor: 0.85,
                child: DictionaryLookupPanel(
                  word: note.lemma!,
                  originalContext: original,
                  onClose: () => Navigator.pop(context),
                ),
              ),
            );
          },
        ),
      );
    } catch (_) {
      if (mounted && _allowed(ref, watch: false)) {
        ScaffoldMessenger.of(context)
            .showSnackBar(const SnackBar(content: Text('無法開啟字典，請重試。')));
      }
    } finally {
      if (mounted) setState(() => _openingDictionary = false);
    }
  }
}

String clipKey(String itemId, int index) => '$itemId:$index';

final class _LearningNoteTile extends StatefulWidget {
  const _LearningNoteTile({
    super.key,
    required this.note,
    required this.dictionaryEnabled,
    this.initiallyExpanded = false,
    this.contextual = false,
    this.deep = false,
    this.expanded = false,
    this.onToggle,
    this.onDeep,
    this.focusedOccurrence,
    this.activeClipKey,
    this.clipEnabled = true,
    this.transportAvailable = true,
    this.onClip,
    this.onLocate,
    this.onDictionary,
    this.studyStatus,
    this.studySaved = false,
    this.studyEnabled = false,
    this.onStudy,
    this.onSaveStudy,
  });
  final LearningNote note;
  final StudyStatus? studyStatus;
  final bool studySaved, studyEnabled;
  final ValueChanged<StudyStatus>? onStudy;
  final VoidCallback? onSaveStudy;
  final bool dictionaryEnabled;
  final bool initiallyExpanded;
  final bool contextual, deep, expanded;
  final VoidCallback? onToggle, onDeep;
  final int? focusedOccurrence;
  final bool clipEnabled, transportAvailable;
  final String? activeClipKey;
  final ValueChanged<int>? onClip;
  final ValueChanged<int>? onLocate;
  final ValueChanged<int>? onDictionary;

  @override
  State<_LearningNoteTile> createState() => _LearningNoteTileState();
}

final class _LearningNoteTileState extends State<_LearningNoteTile> {
  int _visibleContexts = 10;
  LearningNote get note => widget.note;
  bool get dictionaryEnabled => widget.dictionaryEnabled;
  ValueChanged<int>? get onDictionary => widget.onDictionary;

  String get _type => switch (note.category) {
    LearningNotesCategory.vocabulary => note.partOfSpeech ?? '單字',
    LearningNotesCategory.expression => switch (note.subtype) {
      'idiom' => '慣用語',
      'phrasalVerb' => '片語動詞',
      'collocation' => '搭配詞',
      'fixedExpression' => '固定用語',
      'discourseMarker' => '語篇標記',
      'pattern' => '句型用語',
      _ => '片語',
    },
    LearningNotesCategory.grammar => switch (note.subtype) {
      'tense' => '時態',
      'clause' => '子句',
      'structure' => '句型結構',
      'pattern' => '句型規則',
      _ => '文法',
    },
    LearningNotesCategory.sentenceAnalysis => '長難句解析',
  };

  @override
  Widget build(BuildContext context) {
    final colors = EditorialColors.of(context);
    final theme = Theme.of(context);
    if (!widget.contextual && !widget.deep) return _browse(context);
    final isAnalysis = note.grammar != null || note.sentenceAnalysis != null;
    final focus = widget.focusedOccurrence;
    final orderedContexts = [
      if (focus != null && focus >= 0 && focus < note.contexts.length)
        (focus, note.contexts[focus]),
      if (!widget.contextual)
        ...note.contexts.indexed.where((entry) => entry.$1 != focus),
    ];
    final sourceContexts = <Widget>[
      if (note.contexts.isNotEmpty) ...[
        _heading(context, '字幕原句（${note.contexts.length}）'),
        for (final (index, original) in orderedContexts.take(_visibleContexts))
          Container(
            margin: const EdgeInsets.only(bottom: EditorialSpacing.md),
            padding: EdgeInsets.all(widget.contextual ? 0 : 12),
            decoration: widget.contextual
                ? null
                : BoxDecoration(
                    color: colors.activeSubtitle,
                    borderRadius: BorderRadius.circular(8),
                  ),

            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (index == focus)
                  Text('點選的字幕原句', style: theme.textTheme.labelMedium),
                _originalText(context, original, size: 18),
                Wrap(
                  spacing: 4,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    if (widget.onLocate != null &&
                        original.originalContext != null)
                      TextButton.icon(
                        onPressed:
                            widget.clipEnabled && widget.activeClipKey == null
                            ? () => widget.onLocate!(index)
                            : null,
                        icon: const Icon(Icons.my_location),
                        label: const Text('定位原文字幕'),
                      ),
                    if (widget.onClip != null &&
                        original.originalContext != null)
                      TextButton.icon(
                        onPressed:
                            widget.clipEnabled &&
                                (widget.activeClipKey == null ||
                                    widget.activeClipKey ==
                                        clipKey(note.id, index))
                            ? () => widget.onClip!(index)
                            : null,
                        icon: Icon(
                          widget.activeClipKey == clipKey(note.id, index)
                              ? Icons.stop_circle_outlined
                              : Icons.play_circle_outline,
                        ),
                        label: Text(
                          widget.activeClipKey == clipKey(note.id, index)
                              ? '停止原音'
                              : '播放字幕原音（整句）',
                        ),
                      ),
                    if (note.grammar != null || note.sentenceAnalysis != null)
                      DictionarySpeechButton(
                        enabled: widget.transportAvailable,
                        text: original.english,
                        locale: 'en-US',
                        label: '朗讀字幕原句',
                        caption: 'TTS 朗讀原句',
                      ),
                  ],
                ),
                if (original.matchedText != original.english || !isAnalysis)
                  Text(
                    '出現詞句：${original.matchedText}',
                    style: theme.textTheme.bodySmall,
                  ),
                if (original.translations.isNotEmpty) ...[
                  Text('對應中文字幕（可能含相鄰句）', style: theme.textTheme.bodySmall),
                  Text(
                    original.translations.join('\n'),
                    style: EditorialTypography.translation(
                      context,
                      color: readableTranslation(
                        colors.textSecondary,
                        colors.background,
                        1,
                      ),
                    ),
                  ),
                ] else
                  const Text('未提供已驗證的對應中文字幕'),
                if (index > 0 && onDictionary != null)
                  TextButton(
                    onPressed: dictionaryEnabled
                        ? () => onDictionary!(index)
                        : null,
                    child: const Text('查字典並補加此原句'),
                  ),
              ],
            ),
          ),
      ],
      if (!widget.contextual && note.contexts.length > _visibleContexts)
        TextButton(
          onPressed: () => setState(() => _visibleContexts += 10),
          child: const Text('顯示更多原句'),
        ),
    ];
    final primaryActions = <Widget>[
      if (note.category == LearningNotesCategory.vocabulary ||
          note.category == LearningNotesCategory.expression)
        DictionarySpeechButton(
          enabled: widget.transportAvailable,
          text: note.lemma ?? note.displayText,
          locale: 'en-US',
          label: '朗讀 ${note.displayText}',
          caption: '朗讀',
        ),
      if (onDictionary != null)
        TextButton.icon(
          onPressed: dictionaryEnabled
              ? () => onDictionary!(
                  focus != null && focus >= 0 && focus < note.contexts.length
                      ? focus
                      : 0,
                )
              : null,
          icon: const Icon(Icons.menu_book_outlined),
          label: const Text('查字典／收藏'),
        ),
    ];
    final studyActions = <Widget>[
      const Text('學習狀態'),
      DropdownButton<StudyStatus>(
        key: ValueKey('study-status-${note.id}'),
        value: widget.studyStatus,
        items: [
          for (final status in StudyStatus.values)
            DropdownMenuItem(value: status, child: Text(status.label)),
        ],
        onChanged: widget.studyEnabled && widget.onStudy != null
            ? (status) {
                if (status != null) widget.onStudy!(status);
              }
            : null,
      ),
      if (widget.onSaveStudy != null)
        TextButton.icon(
          onPressed: widget.studyEnabled ? widget.onSaveStudy : null,
          icon: Icon(
            widget.studySaved ? Icons.bookmark : Icons.bookmark_border,
          ),
          label: Text(widget.studySaved ? '取消收藏學習重點' : '收藏學習重點'),
        ),
    ];
    final detailedBody = <Widget>[
      Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (!widget.contextual)
            Container(
              key: ValueKey('deep-actions-${note.id}'),
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
              decoration: BoxDecoration(
                color: colors.surface,
                border: Border.all(color: colors.divider),
                borderRadius: BorderRadius.circular(8),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (primaryActions.isNotEmpty)
                    Wrap(
                      spacing: 4,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: primaryActions,
                    ),
                  if (widget.studyStatus != null)
                    Wrap(
                      spacing: 8,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: studyActions,
                    ),
                ],
              ),
            )
          else ...[
            Wrap(
              crossAxisAlignment: WrapCrossAlignment.center,
              children: primaryActions,
            ),
            if (widget.studyStatus != null)
              Wrap(
                spacing: EditorialSpacing.sm,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: studyActions,
              ),
          ],
          if (isAnalysis && !widget.contextual) ...sourceContexts,
          _section(context, 'AI 語境解說', Text(note.explanation)),
          if (note.grammar case final grammar?) ...[
            _section(context, '文法規則（AI）', Text(grammar.rule)),
            _section(
              context,
              '句型結構（AI）',
              widget.contextual
                  ? _analysisBlock(context, grammar.structure)
                  : _formulaBlock(context, grammar.structure),
            ),
            if (!widget.contextual)
              _section(
                context,
                'AI 改寫（非原始字幕）',
                Text(
                  grammar.rewrite,
                  style: EditorialTypography.english(context),
                ),
              ),
            if (!widget.contextual && grammar.commonMistakes.isNotEmpty) ...[
              _heading(context, '常見錯誤與說明（AI）'),
              for (final mistake in grammar.commonMistakes)
                Padding(
                  padding: const EdgeInsets.only(bottom: EditorialSpacing.sm),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Text(
                        mistake.english,
                        style: EditorialTypography.english(context),
                      ),
                      Text(
                        mistake.zhTw,
                        style: EditorialTypography.translation(context),
                      ),
                    ],
                  ),
                ),
            ],
          ],
          if (note.sentenceAnalysis case final analysis?) ...[
            _section(
              context,
              '句子主幹（AI 分析）',
              _analysisBlock(context, analysis.mainClause),
            ),
            _heading(context, '逐步拆解（AI 分析）'),
            for (final (index, step)
                in (widget.contextual ? analysis.steps.take(2) : analysis.steps)
                    .indexed)
              Padding(
                padding: const EdgeInsets.only(bottom: EditorialSpacing.md),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Text('步驟 ${index + 1}', style: theme.textTheme.labelMedium),
                    _analysisBlock(context, step.text),
                    const SizedBox(height: EditorialSpacing.xs),
                    Text(step.explanation),
                  ],
                ),
              ),
          ],
          if (note.lemma != null && note.lemma != note.displayText)
            _section(context, '原形', Text(note.lemma!)),
          if (note.sense != null)
            _section(context, '語境義（英文）', Text(note.sense!)),
          if (note.usage != null) _section(context, '用法', Text(note.usage!)),
          if (note.collocations.isNotEmpty)
            _section(context, '常見搭配', _terms(context, note.collocations)),
          if (note.wordFamily.isNotEmpty)
            _section(context, '衍生詞', _terms(context, note.wordFamily)),
          if (note.alternatives.isNotEmpty)
            _section(context, '相近用語', _terms(context, note.alternatives)),
          if (!isAnalysis && !widget.contextual) ...sourceContexts,
          if (note.examples.isNotEmpty) ...[
            _heading(context, 'AI 自造例句（非原始字幕）'),
            for (final example
                in widget.contextual ? note.examples.take(1) : note.examples)
              Padding(
                padding: const EdgeInsets.only(bottom: EditorialSpacing.sm),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (!widget.contextual)
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Expanded(
                            child: Text(
                              example.english,
                              style: EditorialTypography.english(context),
                            ),
                          ),
                          DictionarySpeechButton(
                            enabled: widget.transportAvailable,
                            text: example.english,
                            locale: 'en-US',
                            label: '朗讀 AI 英文例句',
                          ),
                        ],
                      )
                    else
                      Text(
                        example.english,
                        style: EditorialTypography.english(context),
                      ),
                    Text(
                      example.zhTw,
                      style: EditorialTypography.translation(context),
                    ),
                    if (widget.contextual)
                      Align(
                        alignment: Alignment.centerLeft,
                        child: DictionarySpeechButton(
                          enabled: widget.transportAvailable,
                          text: example.english,
                          locale: 'en-US',
                          label: '朗讀 AI 英文例句',
                          caption: '朗讀例句',
                        ),
                      ),
                  ],
                ),
              ),
          ],
          if (widget.contextual) ...sourceContexts,
        ],
      ),
    ];
    if (!widget.contextual) {
      return Padding(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _header(context, deep: true),
            const SizedBox(height: 12),
            Divider(color: colors.divider),
            ...detailedBody,
          ],
        ),
      );
    }
    return EditorialListRow(
      child: ExpansionTile(
        key: PageStorageKey('note-${note.id}-${widget.initiallyExpanded}'),
        initiallyExpanded: widget.initiallyExpanded,
        tilePadding: const EdgeInsets.symmetric(
          horizontal: EditorialSpacing.lg,
          vertical: EditorialSpacing.sm,
        ),
        childrenPadding: const EdgeInsets.fromLTRB(
          EditorialSpacing.lg,
          0,
          EditorialSpacing.lg,
          EditorialSpacing.lg,
        ),
        title: Text(
          note.displayText,
          style: EditorialTypography.english(context, size: 24, height: 1.2),
        ),
        subtitle: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              [
                _type,
                if (note.cefr != null) 'CEFR ${note.cefr}（估計）',
                ?note.ipa,
                if (widget.studyStatus != null) widget.studyStatus!.label,
                if (widget.studySaved) '已收藏',
              ].join(' · '),
              style: theme.textTheme.bodySmall?.copyWith(
                color: colors.textSecondary,
              ),
            ),
            Text(note.meaning, style: EditorialTypography.translation(context)),
          ],
        ),
        children: detailedBody,
      ),
    );
  }

  bool get _lexical =>
      note.category == LearningNotesCategory.vocabulary ||
      note.category == LearningNotesCategory.expression;

  Widget _header(BuildContext context, {bool deep = false}) {
    final colors = EditorialColors.of(context);
    final theme = Theme.of(context);
    final title = Text(
      note.displayText,
      style: _lexical
          ? EditorialTypography.english(
              context,
              size: deep ? 32 : 22,
              height: 1.18,
            )
          : theme.textTheme.titleMedium?.copyWith(
              fontWeight: FontWeight.w600,
              height: 1.35,
            ),
    );
    final metadata = <String>[
      _type,
      if (note.cefr != null) deep ? 'CEFR ${note.cefr}（估計）' : '${note.cefr}（估）',
      if (!deep &&
          widget.studyStatus != null &&
          widget.studyStatus != StudyStatus.unseen)
        widget.studyStatus!.label,
      if (!deep && widget.studySaved) '已收藏',
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  title,
                  if (!deep &&
                      !widget.expanded &&
                      note.category == LearningNotesCategory.sentenceAnalysis &&
                      note.contexts.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.only(top: 4),
                      child: Text(
                        note.contexts.first.english,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: EditorialTypography.english(
                          context,
                          size: 15,
                          height: 1.3,
                        ),
                      ),
                    ),
                  const SizedBox(height: 2),
                  Text(
                    [
                      if (!deep && note.ipa != null) note.ipa!,
                      ...metadata,
                    ].join(' · '),
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: colors.textSecondary,
                      height: 1.4,
                    ),
                  ),
                  if (deep && note.ipa != null)
                    Text(
                      note.ipa!,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: colors.textSecondary,
                      ),
                    ),
                  if (note.category == LearningNotesCategory.vocabulary &&
                      note.ipa == null &&
                      deep)
                    Text(
                      '教材尚未提供音標',
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: colors.textSecondary,
                      ),
                    ),
                  const SizedBox(height: 3),
                  Text(
                    note.meaning,
                    style: EditorialTypography.translation(
                      context,
                      size: deep ? 17 : 14,
                    ),
                  ),
                ],
              ),
            ),
            if (!deep && _lexical)
              DictionarySpeechButton(
                enabled: widget.transportAvailable,
                text: note.lemma ?? note.displayText,
                locale: 'en-US',
                label: '朗讀 ${note.displayText}',
              ),
            if (!deep)
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 8),
                child: Icon(
                  widget.expanded ? Icons.expand_less : Icons.expand_more,
                  size: 18,
                  color: colors.textSecondary,
                ),
              ),
          ],
        ),
      ],
    );
  }

  Widget _browse(BuildContext context) {
    final colors = EditorialColors.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 3, 12, 3),
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: colors.surface,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(
            color: widget.expanded
                ? colors.primary.withValues(alpha: .65)
                : colors.divider,
          ),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Semantics(
              expanded: widget.expanded,
              child: Material(
                color: Colors.transparent,
                child: InkWell(
                  borderRadius: BorderRadius.circular(12),
                  onTap: widget.onToggle,
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(12, 8, 3, 8),
                    child: _header(context),
                  ),
                ),
              ),
            ),
            if (widget.expanded)
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Divider(color: colors.divider, height: 1),
                    const SizedBox(height: 4),
                    if (note.grammar case final grammar?) ...[
                      _section(
                        context,
                        '句型結構（AI）',
                        _formulaBlock(context, grammar.structure),
                      ),
                      const SizedBox(height: 8),
                    ],
                    if (note.sentenceAnalysis case final analysis?) ...[
                      _section(
                        context,
                        '句子主幹（AI 分析）',
                        _analysisBlock(context, analysis.mainClause),
                      ),
                      const SizedBox(height: 8),
                    ],
                    if (note.contexts.isNotEmpty)
                      _contextPreview(
                        context,
                        widget.focusedOccurrence != null &&
                                widget.focusedOccurrence! >= 0 &&
                                widget.focusedOccurrence! < note.contexts.length
                            ? widget.focusedOccurrence!
                            : 0,
                      )
                    else
                      const Text('尚未提供字幕原句'),
                    if (note.sentenceAnalysis case final analysis?) ...[
                      _heading(context, '逐步拆解（摘要）'),
                      for (final (i, step) in analysis.steps.take(2).indexed)
                        Padding(
                          padding: const EdgeInsets.only(bottom: 8),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                '${i + 1}. ${step.text}',
                                style: EditorialTypography.english(
                                  context,
                                  size: 16,
                                  height: 1.3,
                                ),
                              ),
                              Text(
                                step.explanation,
                                style: Theme.of(context).textTheme.bodySmall,
                              ),
                            ],
                          ),
                        ),
                    ] else ...[
                      const SizedBox(height: 4),
                      if (note.examples.isNotEmpty)
                        _examplePreview(context, note.examples.first)
                      else
                        Text(
                          '尚未提供延伸例句',
                          style: Theme.of(context).textTheme.bodySmall
                              ?.copyWith(color: colors.textSecondary),
                        ),
                    ],
                    const SizedBox(height: 4),
                    OutlinedButton.icon(
                      key: ValueKey('deep-study-button-${note.id}'),
                      onPressed:
                          widget.clipEnabled &&
                              widget.activeClipKey == null &&
                              dictionaryEnabled
                          ? widget.onDeep
                          : null,
                      style: OutlinedButton.styleFrom(
                        minimumSize: const Size(44, 44),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 6,
                        ),
                        foregroundColor: colors.primary,
                        backgroundColor: colors.primary.withValues(alpha: .06),
                        side: BorderSide(
                          color: colors.primary.withValues(alpha: .65),
                        ),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(8),
                        ),
                      ),
                      icon: const Icon(Icons.arrow_forward, size: 18),
                      label: const Text('深入學習'),
                    ),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _originalText(
    BuildContext context,
    LearningNoteContext original, {
    double size = 17,
  }) {
    final style = EditorialTypography.english(
      context,
      size: size,
      height: 1.35,
    );
    final start = original.matchStart, end = original.matchEnd;
    if (start == null ||
        end == null ||
        start < 0 ||
        start >= end ||
        end > original.english.length ||
        original.english.substring(start, end) != original.matchedText ||
        original.matchedText == original.english) {
      return Text(original.english, style: style);
    }
    return Text.rich(
      TextSpan(
        children: [
          TextSpan(text: original.english.substring(0, start)),
          TextSpan(
            text: original.english.substring(start, end),
            style: TextStyle(
              color: EditorialColors.of(context).primary,
              fontWeight: FontWeight.w600,
            ),
          ),
          TextSpan(text: original.english.substring(end)),
        ],
      ),
      style: style,
    );
  }

  Widget _contextPreview(BuildContext context, int index) {
    final original = note.contexts[index];
    final colors = EditorialColors.of(context);
    final theme = Theme.of(context);
    final playing = widget.activeClipKey == clipKey(note.id, index);
    return Container(
      key: ValueKey('preview-original-${note.id}'),
      padding: const EdgeInsets.fromLTRB(12, 0, 8, 6),
      decoration: BoxDecoration(
        color: colors.activeSubtitle,
        borderRadius: BorderRadius.circular(8),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  '01  字幕原句',
                  style: theme.textTheme.labelMedium?.copyWith(
                    color: colors.primary,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              if (widget.onClip != null && original.originalContext != null)
                _sourceAction(
                  context,
                  tooltip: playing ? '停止原音' : '播放字幕原音（整句）',
                  label: playing ? '停止' : '原音',
                  onPressed:
                      widget.clipEnabled &&
                          (widget.activeClipKey == null || playing)
                      ? () => widget.onClip!(index)
                      : null,
                  icon: playing
                      ? Icons.stop_circle_outlined
                      : Icons.play_circle_outline,
                )
              else
                DictionarySpeechButton(
                  enabled: widget.transportAvailable,
                  text: original.english,
                  locale: 'en-US',
                  label: '朗讀字幕原句',
                ),
              if (widget.onLocate != null && original.originalContext != null)
                _sourceAction(
                  context,
                  tooltip: '定位原文字幕',
                  label: '定位',
                  onPressed: widget.clipEnabled && widget.activeClipKey == null
                      ? () => widget.onLocate!(index)
                      : null,
                  icon: Icons.my_location,
                ),
            ],
          ),
          const SizedBox(height: 2),
          _originalText(context, original),
          if (original.translations.isNotEmpty) ...[
            const SizedBox(height: 5),
            Text(
              original.translations.join('\n'),
              style: EditorialTypography.translation(
                context,
                size: 14,
                color: colors.textSecondary,
              ),
            ),
            Text(
              '對應中文字幕（可能含相鄰句）',
              style: theme.textTheme.bodySmall?.copyWith(
                color: colors.textSecondary,
              ),
            ),
          ] else
            Text('未提供已驗證的對應中文字幕', style: theme.textTheme.bodySmall),
        ],
      ),
    );
  }

  Widget _sourceAction(
    BuildContext context, {
    required String tooltip,
    required String label,
    required IconData icon,
    required VoidCallback? onPressed,
  }) {
    final showLabel =
        MediaQuery.sizeOf(context).width >= 360 &&
        MediaQuery.textScalerOf(context).scale(12) <= 15;
    final colors = EditorialColors.of(context);
    if (!showLabel) {
      return IconButton(
        tooltip: tooltip,
        onPressed: onPressed,
        icon: Icon(icon, size: 20),
        style: IconButton.styleFrom(
          minimumSize: const Size(44, 44),
          padding: EdgeInsets.zero,
          foregroundColor: colors.primary,
        ),
      );
    }
    return Tooltip(
      message: tooltip,
      child: TextButton.icon(
        onPressed: onPressed,
        icon: Icon(icon, size: 18),
        label: Text(label),
        style: TextButton.styleFrom(
          foregroundColor: colors.primary,
          minimumSize: const Size(44, 44),
          padding: const EdgeInsets.symmetric(horizontal: 6),
          textStyle: Theme.of(context).textTheme.labelSmall,
        ),
      ),
    );
  }

  Widget _examplePreview(BuildContext context, LearningNoteExample example) {
    final theme = Theme.of(context);
    final colors = EditorialColors.of(context);
    return Column(
      key: ValueKey('preview-example-${note.id}'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                '02  延伸例句（AI）',
                style: theme.textTheme.labelMedium?.copyWith(
                  color: colors.primary,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
            DictionarySpeechButton(
              enabled: widget.transportAvailable,
              text: example.english,
              locale: 'en-US',
              label: '朗讀 AI 英文例句',
            ),
          ],
        ),
        _exampleText(context, example.english),
        const SizedBox(height: 4),
        Text(
          example.zhTw,
          style: EditorialTypography.translation(
            context,
            size: 14,
            color: colors.textSecondary,
          ),
        ),
      ],
    );
  }

  Widget _exampleText(BuildContext context, String text) {
    final style = EditorialTypography.english(context, size: 17, height: 1.35);
    if (!_lexical) return Text(text, style: style);
    final target = note.lemma ?? note.displayText;
    if (target.isEmpty) return Text(text, style: style);
    // V1 has no verified example offsets: highlight only a unique, exact
    // word/phrase match, not inferred inflections or fabricated coordinates.
    final matches = RegExp(
      r'\b' + RegExp.escape(target) + r'\b',
      caseSensitive: false,
    ).allMatches(text).toList();
    if (matches.length != 1) return Text(text, style: style);
    final match = matches.single;
    return Text.rich(
      TextSpan(
        children: [
          TextSpan(text: text.substring(0, match.start)),
          TextSpan(
            text: match.group(0),
            style: TextStyle(
              color: EditorialColors.of(context).primary,
              fontWeight: FontWeight.w600,
            ),
          ),
          TextSpan(text: text.substring(match.end)),
        ],
      ),
      style: style,
    );
  }

  Widget _terms(BuildContext context, List<String> terms) {
    final colors = EditorialColors.of(context);
    return Wrap(
      spacing: 6,
      runSpacing: 6,
      children: [
        for (final term in terms)
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
            decoration: BoxDecoration(
              color: colors.surface,
              border: Border.all(color: colors.divider),
              borderRadius: BorderRadius.circular(6),
            ),
            child: Text(term, style: Theme.of(context).textTheme.bodyMedium),
          ),
      ],
    );
  }

  Widget _formulaBlock(BuildContext context, String text) {
    final colors = EditorialColors.of(context);
    return DecoratedBox(
      decoration: BoxDecoration(
        color: colors.surface,
        border: Border(
          left: BorderSide(color: colors.primary, width: 3),
          top: BorderSide(color: colors.divider),
          bottom: BorderSide(color: colors.divider),
          right: BorderSide(color: colors.divider),
        ),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        child: Text(
          text,
          style: Theme.of(context).textTheme.titleMedium?.copyWith(
            color: colors.primary,
            fontWeight: FontWeight.w600,
            height: 1.45,
          ),
        ),
      ),
    );
  }

  Widget _analysisBlock(BuildContext context, String text) => DecoratedBox(
    decoration: BoxDecoration(
      color: EditorialColors.of(context).activeSubtitle,
      borderRadius: BorderRadius.circular(EditorialRadius.medium),
    ),
    child: Padding(
      padding: const EdgeInsets.all(EditorialSpacing.md),
      child: Text(text, style: EditorialTypography.english(context)),
    ),
  );

  Widget _heading(BuildContext context, String title) => Padding(
    padding: EdgeInsets.only(
      top: widget.contextual ? EditorialSpacing.md : EditorialSpacing.lg,
      bottom: EditorialSpacing.sm,
    ),
    child: Semantics(
      header: true,
      child: Text(
        title,
        style: Theme.of(context).textTheme.labelLarge?.copyWith(
          color: EditorialColors.of(context).primary,
          fontWeight: FontWeight.w600,
        ),
      ),
    ),
  );
  Widget _section(BuildContext context, String title, Widget content) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [_heading(context, title), content],
  );
}
