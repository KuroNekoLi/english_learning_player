import 'dart:async';
import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../../core/account/account_scope_providers.dart';
import '../../../core/design_system/editorial_tokens.dart';
import '../../../core/diagnostics/playback_diagnostics.dart';
import '../../dictionary/domain/dictionary_repository.dart';
import '../../dictionary/widgets/dictionary_lookup_panel.dart';
import '../../learning/domain/learning_session.dart';
import '../../player/player_view_model.dart';
import '../../subtitles/domain/subtitle_models.dart';
import '../domain/learning_content_repository.dart';
import '../domain/learning_notes.dart';
import '../domain/learning_playback_index.dart';
import '../domain/personal_learning.dart';
import '../learning_notes_view_model.dart';
import '../learning_playback_dependencies.dart';
import '../personal_learning_view_model.dart';
import 'learning_note_card.dart';
import 'learning_notes_contextual_list.dart';
import 'learning_notes_helpers.dart';
import 'learning_notes_list_header.dart';
import 'personal_learning_settings.dart';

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

String clipKey(String itemId, int index) => learningClipKey(itemId, index);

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
  late bool _followCurrentCue = widget.initialFollowCurrentCue;
  bool _showEmbeddedFilters = false;
  String? _expandedItem, _expandedDocument, _deepItem, _deepDocument;
  String? _historicalId;
  LearningNotesLevel _level = LearningNotesLevel.all;
  bool _onlyInitialCue = false;
  StudyFilter _studyFilter = StudyFilter.all;
  bool _savingStudy = false;
  bool _openingDictionary = false;
  bool _loadingClip = false;
  bool _cancelledClip = false;
  PlayerViewModel? _clipPlayer;

  LearningHighlight? get _contextualSelection => widget.contextualHighlights
      .where(
        (h) =>
            h.itemId == _focusedItem && h.occurrenceIndex == _focusedOccurrence,
      )
      .firstOrNull;

  PersonalLearningRequest get _personalRequest =>
      personalRequest(widget.request);

  LearningNotesRequest get _request => (
    ownerId: widget.request.ownerId,
    cloudUid: widget.request.cloudUid,
    materialId: widget.request.materialId,
    materialTitle: widget.request.materialTitle,
    documentId: _historicalId,
  );

  void _closeDeep() {
    if (!mounted) return;
    _cancelClip();
    setState(() {
      _deepItem = null;
      _deepDocument = null;
    });
  }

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

  void _attachListeners(bool allowed) {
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
    if (!widget.guardPlayer) return;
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
    if (!allowed) return;
    ref.listen(learningNotesProvider(_request), (previous, next) {
      final invalid =
          next.isLoading ||
          next.hasError ||
          next.asData?.value.isCurrent != true ||
          (widget.contextual &&
              next.asData?.value.documentId != widget.initialDocumentId);
      if (invalid) {
        if (widget.contextual && previous?.asData != null) {
          ref.read(playerViewModelProvider.notifier).cancelContextualPause();
        }
        _cancelClip(resumePlaying: false, reason: 'notes_refresh_or_changed');
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final allowed = _allowed(ref);
    final personal = allowed
        ? ref.watch(personalLearningProvider(_personalRequest))
        : null;
    _attachListeners(allowed);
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
                error: (_, _) => LearningNotesEmptyMessage(
                  title: '無法載入學習教材',
                  body: '請重試。原始字幕與既有教材不受影響。',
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
        : const LearningNotesEmptyMessage(
            title: '目前無法檢視學習筆記',
            body: '帳號、教材或精聽模式已變更。請返回播放器。',
          );
    if (widget.contextual || widget.embedded) return content;
    return Scaffold(
      appBar: AppBar(title: const Text('學習筆記'), actions: actions),
      body: SafeArea(child: content),
    );
  }

  Widget _content(
    LearningNotesState data,
    PersonalLearningSnapshot? personal,
    bool personalReady, {
    List<Widget> actions = const [],
  }) {
    if (widget.contextual) {
      if (!data.isCurrent || data.documentId != widget.initialDocumentId) {
        return const LearningNotesEmptyMessage(
          title: '教材已變更',
          body: '請關閉學習卡片，再由字幕重新開啟。',
        );
      }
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
      return LearningNotesContextualList(
        available: available,
        selected: selected,
        focusedItem: _focusedItem,
        focusedOccurrence: _focusedOccurrence,
        initialCueId: widget.initialCueId,
        contextualRequest: widget.contextualRequest!,
        scrollController: widget.contextualScrollController,
        activeClip: activeClip,
        loadingClip: _loadingClip,
        openingDictionary: _openingDictionary,
        hasOpenFull: widget.onOpenFull != null,
        onShowAll: () => setState(() {
          _focusedItem = null;
          _focusedOccurrence = null;
        }),
        onSelectItem: (itemId, occurrenceIndex) => setState(() {
          _focusedItem = itemId;
          _focusedOccurrence = occurrenceIndex;
        }),
        onOpenFull: () {
          if (_allowed(ref, watch: false) && _contextualSelection != null) {
            widget.onOpenFull!(_contextualSelection!);
          }
        },
        buildSelectedTile: (note) => _noteTile(
          data,
          note,
          personal,
          personalReady,
          focusedId: note.id,
          activeClip: activeClip,
        ),
      );
    }
    return _buildBrowsingContent(data, personal, personalReady, actions);
  }

  Widget _buildBrowsingContent(
    LearningNotesState data,
    PersonalLearningSnapshot? personal,
    bool personalReady,
    List<Widget> actions,
  ) {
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
              return LearningNotesListHeader(
                data: data,
                materialTitle: widget.request.materialTitle,
                embedded: widget.embedded,
                showFilters: showFilters,
                showEmbeddedFilters: _showEmbeddedFilters,
                focusedOnly: focusedOnly,
                historicalId: _historicalId,
                initialCueId: widget.initialCueId,
                guardPlayer: widget.guardPlayer,
                onlyInitialCue: _onlyInitialCue,
                followCurrentCue: _followCurrentCue,
                cueFilter: cueFilter,
                noCue: noCue,
                level: _level,
                studyFilter: _studyFilter,
                categories: widget.categories,
                visibleCategory: visibleCategory,
                lessonVocabularyCategory: lessonVocabularyCategory,
                notesEmpty: notes.isEmpty,
                activePersonal: activePersonal,
                personalReady: personalReady,
                actions: actions,
                countFor: (category) => filtered(category).length,
                onClearFocus: () => setState(() => _focusedItem = null),
                onChooseVersion: _chooseVersion,
                onExitHistory: () => setState(() {
                  _historicalId = null;
                  _onlyInitialCue = false;
                }),
                onSelectCategory: (category) => setState(() {
                  _category = category;
                  _categoryManuallySelected = true;
                  _focusedItem = null;
                }),
                onToggleEmbeddedFilters: () => setState(() {
                  _focusedItem = null;
                  _showEmbeddedFilters = !_showEmbeddedFilters;
                }),
                onLevelChanged: (level) => setState(() => _level = level),
                onStudyFilterChanged: (filter) =>
                    setState(() => _studyFilter = filter),
                onOpenPersonalSettings: _personalSettings,
                onToggleOnlyInitialCue: (v) => setState(() {
                  _onlyInitialCue = v;
                  _followCurrentCue = false;
                  _focusedItem = null;
                }),
                onToggleFollowCurrentCue: (v) => setState(() {
                  _followCurrentCue = v;
                  _onlyInitialCue = false;
                  _focusedItem = null;
                }),
                onOpenLessonVocabulary: (category) => setState(() {
                  _followCurrentCue = false;
                  _onlyInitialCue = false;
                  _focusedItem = null;
                  _category = category;
                  _categoryManuallySelected = true;
                }),
              );
            }
            return _noteTile(
              data,
              notes[index - 1],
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
            _buildDeepOverlay(
              data,
              deep,
              activePersonal,
              personalReady,
              focusedId,
              activeClip,
            ),
        ],
      ),
    );
  }

  Widget _buildDeepOverlay(
    LearningNotesState data,
    LearningNote deep,
    PersonalLearningSnapshot? activePersonal,
    bool personalReady,
    String? focusedId,
    String? activeClip,
  ) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      Padding(
        padding: const EdgeInsets.symmetric(horizontal: EditorialSpacing.md),
        child: Wrap(
          alignment: WrapAlignment.spaceBetween,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            TextButton.icon(
              onPressed: _closeDeep,
              icon: const Icon(Icons.arrow_back),
              label: const Text('返回教材列表'),
            ),
            Text('完整解析', style: Theme.of(context).textTheme.labelMedium),
          ],
        ),
      ),
      const Divider(height: 1),
      Expanded(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 720),
            child: ListView(
              key: ValueKey('deep-study-${data.documentId}-${deep.id}'),
              padding: const EdgeInsets.only(bottom: EditorialSpacing.xxl),
              children: [
                if (!data.isCurrent || _historicalId != null)
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 16),
                    child: LearningNotesNotice(
                      _historicalId != null
                          ? '歷史版本預覽'
                          : learningAvailabilityLabel(data.availability!),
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
  );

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
    return LearningNoteTile(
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
    final key = learningClipKey(note.id, index);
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
