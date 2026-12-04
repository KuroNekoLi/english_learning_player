import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/gestures.dart';

import '../../../core/design_system/editorial_tokens.dart';

import '../../dictionary/widgets/dictionary_word_text.dart';
import '../../dictionary/domain/original_word_context.dart';
import '../../learning/domain/learning_session.dart';
import '../../subtitles/domain/subtitle_time.dart';
import '../../subtitles/domain/subtitle_timeline.dart';
import 'subtitle_cue_card.dart';
import '../subtitle_style.dart';
import '../subtitle_follow_controller.dart';
import '../../learning_content/domain/learning_playback_index.dart';

final class SubtitleTranscript extends StatefulWidget {
  const SubtitleTranscript({
    super.key,
    required this.timeline,
    this.style = const SubtitleStyle(),
    this.savedWords = const {},
    this.learningIndex,
    this.onLearningTap,
    this.onLearningCueTap,
    this.followSuspended = false,
    required this.followController,
    this.transportReady = true,
    this.bookmarkReady = true,
    required this.materialId,
    required this.materialTitle,
    required this.visibility,
    required this.activeCueId,
    required this.intensive,
    required this.isCurrentCueBookmarked,
    required this.onPlayCue,
    required this.onBookmark,
    required this.playing,
    required this.onTogglePlayback,
  });

  final SubtitleTimeline timeline;
  final SubtitleStyle style;
  final Set<String> savedWords;
  final LearningPlaybackIndex? learningIndex;
  final void Function(String cueId, LearningHighlight highlight)? onLearningTap;
  final void Function(String cueId, List<LearningHighlight> items)?
  onLearningCueTap;
  final bool followSuspended;
  final SubtitleFollowController followController;
  final bool transportReady;
  final bool bookmarkReady;
  final String materialId;
  final String materialTitle;
  final SubtitleVisibility visibility;
  final String? activeCueId;
  final bool intensive;
  final bool isCurrentCueBookmarked;
  final Future<void> Function(String cueId) onPlayCue;
  final Future<void> Function() onBookmark;
  final bool playing;
  final Future<void> Function() onTogglePlayback;

  @override
  State<SubtitleTranscript> createState() => _SubtitleTranscriptState();
}

final class _SubtitleTranscriptState extends State<SubtitleTranscript> {
  final _scrollController = ScrollController(keepScrollOffset: false);
  final _dictionaryLookup = DictionaryLookupCoordinator();
  final _rowKeys = <String, GlobalKey>{};
  String? _lastAutoScrolledCueId;
  String? _requestedCueId;
  int _scrollGeneration = 0;
  bool _animating = false;
  int _anchorIndex = 0;
  int _anchorRevision = 0;
  static const _forwardKey = ValueKey('transcriptForward');
  static const _alignment = 0.35;
  bool _activeOffscreen = false;
  final _viewportKey = GlobalKey();
  bool _visibilityCheckScheduled = false;
  bool _manualScrollInProgress = false;
  String? _oneShotCueId;
  late int _lastLocationRequestGeneration;
  void _checkVisibility() {
    if (_visibilityCheckScheduled) return;
    _visibilityCheckScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _visibilityCheckScheduled = false;
      if (!mounted || widget.followController.isFollowing) return;
      final id = widget.activeCueId;
      final offscreen = id != null && !_isCueVisible(id);
      if (offscreen != _activeOffscreen) {
        setState(() => _activeOffscreen = offscreen);
      }
    });
  }

  final _translationOverrides = <String>{};

  @override
  void initState() {
    super.initState();
    _lastLocationRequestGeneration =
        widget.followController.locationRequestGeneration;
    _configureController();
    widget.followController.setPlaying(widget.playing);
    widget.followController.addListener(_onFollowChanged);
    _dictionaryLookup.onChanged = (open) => widget.followController
        .setSuspended(FollowSuspensionReason.dictionary, open);
  }

  void _onFollowChanged() {
    if (!mounted) return;
    if (_lastLocationRequestGeneration !=
        widget.followController.locationRequestGeneration) {
      _lastLocationRequestGeneration =
          widget.followController.locationRequestGeneration;
      _oneShotCueId = widget.activeCueId;
      _invalidateScroll();
    }
    if (widget.followController.isSuspended || widget.followSuspended) {
      _oneShotCueId = null;
    }
    if ((!widget.followController.shouldAutoFollow && _oneShotCueId == null) ||
        widget.followController.isSuspended ||
        widget.followSuspended) {
      _invalidateScroll();
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted &&
            (widget.followController.isSuspended ||
                (!widget.followController.shouldAutoFollow &&
                    _oneShotCueId == null) ||
                widget.followSuspended)) {
          _cancelDrivenScroll();
        }
      });
    }
    setState(() {});
  }

  void _configureController() => widget.followController.configure(
    policy: widget.style.followPolicy,
    resumeDelay: Duration(seconds: widget.style.followResumeDelaySeconds),
  );

  @override
  void didUpdateWidget(SubtitleTranscript oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.style.followPolicy != widget.style.followPolicy ||
        oldWidget.style.followResumeDelaySeconds !=
            widget.style.followResumeDelaySeconds) {
      _configureController();
    }
    if (oldWidget.playing != widget.playing) {
      widget.followController.setPlaying(widget.playing);
    }
    if (oldWidget.followSuspended != widget.followSuspended) {
      _invalidateScroll();
      if (widget.followSuspended) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted && widget.followSuspended) _cancelDrivenScroll();
        });
      }
    }
    if (oldWidget.visibility != widget.visibility ||
        oldWidget.intensive != widget.intensive ||
        oldWidget.materialId != widget.materialId ||
        oldWidget.timeline != widget.timeline) {
      _translationOverrides.clear();
    }
    if (oldWidget.timeline != widget.timeline) {
      // An offset/translation change can replace the timeline without
      // changing the English cue order. Keep the manual reading position.
      final previousAnchor = oldWidget.timeline.lines.isEmpty
          ? null
          : oldWidget.timeline.lines[_anchorIndex].cue.id;
      final nextAnchor = previousAnchor == null
          ? 0
          : widget.timeline.indexOf(previousAnchor) ?? 0;
      if (nextAnchor != _anchorIndex ||
          (previousAnchor != null &&
              widget.timeline.indexOf(previousAnchor) == null)) {
        _anchorIndex = nextAnchor;
        _anchorRevision++;
        _rowKeys.clear();
      }
      _invalidateScroll();
    } else if (oldWidget.style != widget.style ||
        oldWidget.visibility != widget.visibility ||
        oldWidget.intensive != widget.intensive) {
      _invalidateScroll();
    }
  }

  @override
  void dispose() {
    widget.followController.removeListener(_onFollowChanged);
    _dictionaryLookup.onChanged = null;
    widget.followController.setSuspended(
      FollowSuspensionReason.dictionary,
      false,
    );
    _scrollController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    _keepCurrentCueVisible();
    if (!widget.followController.isFollowing) _checkVisibility();
    return Stack(
      children: [
        Listener(
          onPointerSignal: (event) {
            if (event is PointerScrollEvent) {
              _manualScrollInProgress = true;
              _oneShotCueId = null;
              widget.followController.userStartedBrowsing();
            }
          },
          child: NotificationListener<ScrollNotification>(
            onNotification: (notification) {
              if (notification.depth != 0) return false;
              if (notification is ScrollStartNotification &&
                  notification.dragDetails != null) {
                _manualScrollInProgress = true;
                _oneShotCueId = null;
                widget.followController.userStartedBrowsing();
              }
              if (notification is ScrollEndNotification &&
                  _manualScrollInProgress) {
                _manualScrollInProgress = false;
                widget.followController.userScrollSettled();
              }
              _checkVisibility();
              if (notification is ScrollStartNotification) {
                WidgetsBinding.instance.addPostFrameCallback((_) {
                  if (mounted) _dictionaryLookup.close();
                });
              }
              return false;
            },
            child: SelectionArea(
              onSelectionChanged: (selection) =>
                  widget.followController.setSuspended(
                    FollowSuspensionReason.textSelection,
                    selection?.plainText.isNotEmpty == true,
                  ),
              child: SizedBox.expand(
                key: _viewportKey,
                child: KeyedSubtree(
                  key: ValueKey(_anchorRevision),
                  child: CustomScrollView(
                    key: const ValueKey('subtitleTranscriptList'),
                    controller: _scrollController,
                    center: _forwardKey,
                    anchor: _anchorIndex == 0 ? 0 : _alignment,
                    semanticChildCount: widget.timeline.lines.length,
                    slivers: [
                      if (_anchorIndex > 0)
                        SliverPadding(
                          padding: const EdgeInsets.fromLTRB(
                            ReadingWorkspaceSpacing.page,
                            EditorialSpacing.xs,
                            ReadingWorkspaceSpacing.page,
                            0,
                          ),
                          sliver: SliverList(
                            delegate: SliverChildBuilderDelegate(
                              (context, index) =>
                                  _buildCue(context, _anchorIndex - 1 - index),
                              childCount: _anchorIndex,
                              semanticIndexCallback: (_, index) =>
                                  _anchorIndex - 1 - index,
                            ),
                          ),
                        ),
                      SliverPadding(
                        key: _forwardKey,
                        padding: EdgeInsets.fromLTRB(
                          ReadingWorkspaceSpacing.page,
                          _anchorIndex == 0 ? EditorialSpacing.xs : 0,
                          ReadingWorkspaceSpacing.page,
                          EditorialSpacing.lg,
                        ),
                        sliver: SliverList(
                          delegate: SliverChildBuilderDelegate(
                            (context, index) =>
                                _buildCue(context, _anchorIndex + index),
                            childCount:
                                widget.timeline.lines.length - _anchorIndex,
                            semanticIndexOffset: _anchorIndex,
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
        if (!widget.followController.isFollowing && _activeOffscreen)
          Positioned(
            bottom: 12,
            left: 0,
            right: 0,
            child: Center(
              child: FilledButton.tonalIcon(
                onPressed: () {
                  widget.followController.resumeFollowing();
                  _oneShotCueId = widget.activeCueId;
                  _invalidateScroll();
                },
                icon: const Icon(Icons.my_location),
                label: const Text('回到播放位置'),
              ),
            ),
          ),
      ],
    );
  }

  Widget _buildCue(BuildContext context, int index) {
    final line = widget.timeline.lines[index];
    final active = widget.activeCueId == line.cue.id;
    final startMs = subtitleToAudioMs(
      line.cue.startMs,
      widget.timeline.offsetMs,
    );
    final endMs = subtitleToAudioMs(line.cue.endMs, widget.timeline.offsetMs);
    final originalContext = endMs > startMs && line.english.trim().isNotEmpty
        ? OriginalWordContext(
            materialId: widget.materialId,
            materialTitle: widget.materialTitle,
            startMs: startMs < 0 ? 0 : startMs,
            endMs: endMs,
            english: line.english.trim(),
            translations: [
              for (final translation in line.translations)
                if (translation.text.trim().isNotEmpty) translation.text.trim(),
            ],
          )
        : null;
    final canToggleTranslation =
        !widget.intensive &&
        (widget.visibility == SubtitleVisibility.englishOnly ||
            widget.visibility == SubtitleVisibility.bilingual) &&
        line.translations.any((t) => t.text.trim().isNotEmpty);
    final overridden = _translationOverrides.contains(line.cue.id);
    final canShowLearning =
        !widget.intensive &&
        widget.visibility != SubtitleVisibility.hidden &&
        widget.visibility != SubtitleVisibility.chineseOnly;
    final displayedEnglish = line.english
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
    return SubtitleCueCard(
      dictionaryLookup: _dictionaryLookup,
      key: _rowKeys.putIfAbsent(line.cue.id, GlobalKey.new),
      line: line,
      style: widget.style,
      savedWords: widget.savedWords,
      learningHighlights:
          canShowLearning && widget.style.highlightLearningContent
          ? widget.learningIndex?.highlights(line.cue.id, displayedEnglish) ??
                const []
          : const [],
      learningItems: canShowLearning
          ? widget.learningIndex?.itemsForCue(line.cue.id, displayedEnglish) ??
                const []
          : const [],
      onLearningCueTap: widget.onLearningCueTap == null
          ? null
          : (items) {
              _dictionaryLookup.close();
              widget.onLearningCueTap!(line.cue.id, items);
            },
      onLearningTap: widget.onLearningTap == null
          ? null
          : (h) {
              _dictionaryLookup.close();
              widget.onLearningTap!(line.cue.id, h);
            },
      translationOverride: canToggleTranslation && overridden,
      onToggleTranslation: canToggleTranslation
          ? () => setState(() {
              if (!_translationOverrides.remove(line.cue.id)) {
                _translationOverrides.add(line.cue.id);
              }
            })
          : null,
      originalContext: widget.transportReady ? originalContext : null,
      offsetMs: widget.timeline.offsetMs,
      hasChineseTrack: widget.timeline.hasChineseTrack,
      active: active,
      playing: active && widget.playing,
      visibility: widget.intensive && !active
          ? SubtitleVisibility.hidden
          : widget.visibility,
      bookmarked: widget.isCurrentCueBookmarked,
      onPlay: !widget.transportReady
          ? null
          : () {
              if (active) {
                unawaited(widget.onTogglePlayback());
              } else {
                unawaited(() async {
                  await widget.onPlayCue(line.cue.id);
                  widget.followController.onExplicitPlaybackJump();
                }());
              }
            },
      onBookmark: !widget.transportReady || !widget.bookmarkReady
          ? null
          : () => unawaited(widget.onBookmark()),
    );
  }

  void _invalidateScroll() {
    _scrollGeneration++;
    _requestedCueId = null;
    _lastAutoScrolledCueId = null;
  }

  bool _isCurrentRequest(int generation, String cueId) =>
      mounted &&
      (widget.followController.shouldAutoFollow || _oneShotCueId == cueId) &&
      !widget.followController.isSuspended &&
      !widget.followSuspended &&
      _scrollGeneration == generation &&
      widget.activeCueId == cueId;

  ({Rect viewport, Rect row})? _cueBounds(String cueId) {
    final viewport = _viewportKey.currentContext?.findRenderObject();
    final row = _rowKeys[cueId]?.currentContext?.findRenderObject();
    if (viewport is! RenderBox ||
        row is! RenderBox ||
        !viewport.hasSize ||
        !row.hasSize) {
      return null;
    }
    return (
      viewport: viewport.localToGlobal(Offset.zero) & viewport.size,
      row: row.localToGlobal(Offset.zero) & row.size,
    );
  }

  bool _isCueVisible(String cueId) {
    final bounds = _cueBounds(cueId);
    return bounds != null && bounds.viewport.overlaps(bounds.row);
  }

  bool _isCueReadable(String cueId) {
    final bounds = _cueBounds(cueId);
    if (bounds == null) return false;
    return bounds.row.top >= bounds.viewport.top - 1 &&
        (bounds.row.height > bounds.viewport.height
            ? bounds.row.top <= bounds.viewport.top + 1
            : bounds.row.bottom <= bounds.viewport.bottom + 1);
  }

  bool _isCueWithinReadingZone(String cueId) {
    final bounds = _cueBounds(cueId);
    if (bounds == null) return false;
    final viewport = bounds.viewport;
    final row = bounds.row;
    final zoneTop = viewport.top + viewport.height * .2;
    final zoneBottom = viewport.top + viewport.height * .6;
    if (row.height > zoneBottom - zoneTop) {
      return row.top >= zoneTop - 1 &&
          row.top <= zoneBottom &&
          row.bottom <= viewport.bottom + 1;
    }
    return row.top >= zoneTop - 1 && row.bottom <= zoneBottom + 1;
  }

  double _cueAlignment(String cueId) {
    final bounds = _cueBounds(cueId);
    if (bounds != null && bounds.row.height > bounds.viewport.height) return 0;
    if (widget.followController.scrollStrategy ==
        FollowScrollStrategy.fixedAnchor) {
      return _alignment;
    }
    if (bounds == null || bounds.row.height >= bounds.viewport.height) {
      return 0;
    }
    // ensureVisible aligns the same fractional point of row and viewport.
    // Solve for the fraction that puts the row start at zoneTop.
    final desiredTop = bounds.viewport.height * .2;
    return (desiredTop / (bounds.viewport.height - bounds.row.height)).clamp(
      0.0,
      1.0,
    );
  }

  Duration _animationDuration(double distance, double viewportHeight) {
    if (MediaQuery.disableAnimationsOf(context) ||
        distance > viewportHeight * 1.2) {
      return Duration.zero;
    }
    return distance <= viewportHeight * .2
        ? const Duration(milliseconds: 150)
        : const Duration(milliseconds: 210);
  }

  void _keepCurrentCueVisible() {
    if ((!widget.followController.shouldAutoFollow && _oneShotCueId == null) ||
        widget.followController.isSuspended ||
        widget.followSuspended) {
      return;
    }
    final cueId = widget.activeCueId;
    if (cueId == null) {
      if (_requestedCueId != null || _lastAutoScrolledCueId != null) {
        _invalidateScroll();
        final generation = _scrollGeneration;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted &&
              (widget.followController.shouldAutoFollow ||
                  _oneShotCueId == cueId) &&
              _scrollGeneration == generation &&
              widget.activeCueId == null) {
            _cancelDrivenScroll();
          }
        });
      }
      return;
    }
    if (cueId == _requestedCueId || cueId == _lastAutoScrolledCueId) return;
    final generation = ++_scrollGeneration;
    _requestedCueId = cueId;
    _lastAutoScrolledCueId = null;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!_isCurrentRequest(generation, cueId)) return;
      unawaited(_followCue(generation, cueId));
    });
  }

  Future<void> _followCue(int generation, String cueId) async {
    final index = widget.timeline.indexOf(cueId);
    if (index == null || !_scrollController.hasClients) {
      _requestedCueId = null;
      return;
    }
    // A newer cue must stop an older driven scroll even if its own target
    // is already at the correct offset.
    _cancelDrivenScroll();
    final target = _rowKeys[cueId]?.currentContext;
    if (target != null) {
      final bounds = _cueBounds(cueId);
      if (widget.followController.scrollStrategy ==
              FollowScrollStrategy.safeReadingZone &&
          _isCueWithinReadingZone(cueId)) {
        _completeScroll(cueId);
        return;
      }
      final viewportHeight = bounds?.viewport.height ?? 0;
      final targetTop = bounds == null
          ? 0.0
          : bounds.viewport.top + viewportHeight * _cueAlignment(cueId);
      final distance = bounds == null
          ? viewportHeight
          : bounds.row.top - targetTop;
      if (distance.abs() <= 1) {
        _completeScroll(cueId);
        return;
      }
      final duration = _animationDuration(distance.abs(), viewportHeight);
      final startOffset = _scrollController.offset;
      _animating = true;
      await Scrollable.ensureVisible(
        target,
        alignment: _cueAlignment(cueId),
        duration: duration,
        curve: Curves.easeOutCubic,
      );
      if (!_isCurrentRequest(generation, cueId)) return;
      _animating = false;
      if (distance.abs() > 1) {
        widget.followController.recordAutomaticScroll(
          (_scrollController.offset - startOffset).abs(),
        );
      }
      if (_isCueReadable(cueId)) {
        _completeScroll(cueId);
        return;
      }
    }
    if (!_isCurrentRequest(generation, cueId)) return;
    // Re-center the lazy viewport on the actual cue index. Both slivers
    // remain lazy, so no intervening rows or estimated heights are needed.
    setState(() {
      _anchorIndex = index;
      _anchorRevision++;
      _rowKeys.clear();
    });
    widget.followController.recordAutomaticScroll(0);
    await WidgetsBinding.instance.endOfFrame;
    if (!_isCurrentRequest(generation, cueId)) return;
    final anchoredTarget = _rowKeys[cueId]?.currentContext;
    if (anchoredTarget != null &&
        anchoredTarget.mounted &&
        !_isCueReadable(cueId)) {
      // Very tall rows may extend past the initial viewport anchor.
      // Reveal their beginning (or the whole row when it fits) without
      // starting another long-distance animation.
      await Scrollable.ensureVisible(
        anchoredTarget,
        alignment: _cueAlignment(cueId),
      );
      await WidgetsBinding.instance.endOfFrame;
    }
    if (!_isCurrentRequest(generation, cueId)) return;
    if (_isCueVisible(cueId)) {
      _completeScroll(cueId);
    } else {
      // Do not suppress a subsequent retry if layout was not ready.
      _requestedCueId = null;
    }
  }

  void _cancelDrivenScroll() {
    if (!_animating) return;
    _animating = false;
    if (_scrollController.hasClients) {
      _scrollController.jumpTo(_scrollController.offset);
    }
  }

  void _completeScroll(String cueId) {
    _lastAutoScrolledCueId = cueId;
    _requestedCueId = null;
    if (_oneShotCueId == cueId) _oneShotCueId = null;
  }
}
