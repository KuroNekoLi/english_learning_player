import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:material_ui/material_ui.dart';

import 'dictionary_lookup_panel.dart';
import '../../learning_content/domain/learning_playback_index.dart';
import '../domain/original_word_context.dart';

/// The transcript shares one coordinator so only one cue can open a popup.
final class DictionaryLookupCoordinator {
  DictionaryLookupCoordinator({this.onChanged});

  ValueChanged<bool>? onChanged;
  VoidCallback? _dismiss;

  bool get isOpen => _dismiss != null;

  void show(VoidCallback dismiss) {
    if (_dismiss == dismiss) return;
    close();
    _dismiss = dismiss;
    onChanged?.call(true);
  }

  void forget(VoidCallback dismiss) {
    if (_dismiss != dismiss) return;
    _dismiss = null;
    onChanged?.call(false);
  }

  void close() {
    final dismiss = _dismiss;
    _dismiss = null;
    dismiss?.call();
    if (dismiss != null) onChanged?.call(false);
  }
}

final class DictionaryWordText extends StatefulWidget {
  const DictionaryWordText({
    super.key,
    required this.text,
    required this.style,
    this.coordinator,
    this.originalContext,
    this.savedWords = const {},
    this.learningHighlights = const [],
    this.onLearningTap,
    this.onPlainTap,
    this.contextNotes = const {},
    this.highlightPhrase = '',
    this.phraseStyle,
  });

  final String text;
  final TextStyle? style;
  final DictionaryLookupCoordinator? coordinator;
  final OriginalWordContext? originalContext;
  final Set<String> savedWords;
  final List<LearningHighlight> learningHighlights;
  final ValueChanged<LearningHighlight>? onLearningTap;
  final VoidCallback? onPlainTap;
  final String highlightPhrase;
  final TextStyle? phraseStyle;
  final Map<String, String> contextNotes;

  @override
  State<DictionaryWordText> createState() => _DictionaryWordTextState();
}

typedef _LookupTarget = ({String word, int start, Rect bounds});

final class _DictionaryWordTextState extends State<DictionaryWordText> {
  static final _words = RegExp(r"[A-Za-z]+(?:['’][A-Za-z]+)*");
  final _paragraph = GlobalKey();
  final _portal = OverlayPortalController();
  Timer? _hoverTimer;
  Timer? _dismissTimer;
  _LookupTarget? _hoverTarget;
  _LookupTarget? _selected;
  bool _pinned = false;

  @override
  void didUpdateWidget(DictionaryWordText oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.text != widget.text ||
        oldWidget.originalContext?.materialId !=
            widget.originalContext?.materialId) {
      final previous = _selected;
      _cancelHover();
      if (previous != null) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted && identical(_selected, previous)) _hide();
        });
      }
    }
  }

  @override
  void dispose() {
    widget.coordinator?.forget(_hide);
    _cancelHover();
    _dismissTimer?.cancel();
    super.dispose();
  }

  _LookupTarget? _targetAt(Offset globalPosition) {
    final box = _paragraph.currentContext?.findRenderObject();
    if (box is! RenderParagraph || !box.hasSize) return null;
    final position = box.globalToLocal(globalPosition);
    final offset = box.getPositionForOffset(position).offset;
    for (final match in _words.allMatches(widget.text)) {
      if (offset < match.start || offset > match.end) continue;
      final boxes = box.getBoxesForSelection(
        TextSelection(baseOffset: match.start, extentOffset: match.end),
      );
      for (final textBox in boxes) {
        final rect = textBox.toRect();
        if (!rect.contains(position)) continue;
        return (
          word: match.group(0)!.toLowerCase(),
          start: match.start,
          bounds: Rect.fromPoints(
            box.localToGlobal(rect.topLeft),
            box.localToGlobal(rect.bottomRight),
          ),
        );
      }
    }
    return null;
  }

  void _hover(PointerEvent event) {
    if (event.kind != PointerDeviceKind.mouse || _pinned) return;
    final platform = Theme.of(context).platform;
    if (platform == TargetPlatform.android || platform == TargetPlatform.iOS) {
      return;
    }
    final target = _targetAt(event.position);
    if (target == null) {
      _cancelHover();
      _scheduleDismiss();
      return;
    }
    _dismissTimer?.cancel();
    if (_selected == target) {
      _cancelHover();
      return;
    }
    if (_hoverTarget == target) return;
    _cancelHover();
    _hoverTarget = target;
    _hoverTimer = Timer(const Duration(milliseconds: 350), () {
      _hoverTarget = null;
      if (mounted && _targetAt(event.position) == target) _show(target);
    });
  }

  void _cancelHover() {
    _hoverTimer?.cancel();
    _hoverTarget = null;
  }

  void _scheduleDismiss() {
    if (_pinned || _selected == null || (_dismissTimer?.isActive ?? false)) {
      return;
    }
    _dismissTimer = Timer(const Duration(milliseconds: 300), _hide);
  }

  String? _meaningAt(int offset) {
    final text = widget.text.toLowerCase();
    String? meaning;
    var longest = 0;
    for (final entry in widget.contextNotes.entries) {
      final term = entry.key.toLowerCase();
      if (term.length <= longest || entry.value.trim().isEmpty) continue;
      for (final match in RegExp(RegExp.escape(term)).allMatches(text)) {
        if (offset >= match.start && offset < match.end) {
          longest = term.length;
          meaning = '${entry.key}　${entry.value}';
          break;
        }
      }
    }
    return meaning;
  }

  void _show(_LookupTarget target, {bool pinned = false}) {
    _cancelHover();
    _dismissTimer?.cancel();
    widget.coordinator?.show(_hide);
    setState(() {
      _selected = target;
      _pinned = pinned;
    });
    _portal.show();
  }

  void _hide() {
    _cancelHover();
    _dismissTimer?.cancel();
    widget.coordinator?.forget(_hide);
    if (_selected == null || !mounted) return;
    setState(() {
      _selected = null;
      _pinned = false;
    });
    _portal.hide();
  }

  LearningHighlight? _learningAt(Offset globalPosition) {
    final box = _paragraph.currentContext?.findRenderObject();
    if (box is! RenderParagraph || !box.hasSize) return null;
    final position = box.globalToLocal(globalPosition);
    for (final h in widget.learningHighlights) {
      if (box
          .getBoxesForSelection(
            TextSelection(baseOffset: h.start, extentOffset: h.end),
          )
          .any((r) => r.toRect().contains(position))) {
        return h;
      }
    }
    return null;
  }

  @override
  Widget build(BuildContext context) {
    final children = <TextSpan>[];
    final words = _words.allMatches(widget.text).toList();
    final highlights =
        widget.learningHighlights
            .where(
              (h) =>
                  h.start >= 0 &&
                  h.end <= widget.text.length &&
                  h.start < h.end,
            )
            .toList()
          ..sort((a, b) => a.start.compareTo(b.start));
    final phraseStart = widget.highlightPhrase.isEmpty
        ? -1
        : widget.text.toLowerCase().indexOf(
            widget.highlightPhrase.toLowerCase(),
          );
    final phraseEnd = phraseStart + widget.highlightPhrase.length;
    final points = {
      0,
      widget.text.length,
      for (final w in words) ...[w.start, w.end],
      for (final h in highlights) ...[h.start, h.end],
      if (phraseStart >= 0) ...[phraseStart, phraseEnd],
    }.toList()..sort();
    final colors = Theme.of(context).colorScheme;
    var wordIndex = 0, highlightIndex = 0;
    for (var i = 0; i + 1 < points.length; i++) {
      final start = points[i], end = points[i + 1];
      while (wordIndex < words.length && words[wordIndex].end <= start) {
        wordIndex++;
      }
      while (highlightIndex < highlights.length &&
          highlights[highlightIndex].end <= start) {
        highlightIndex++;
      }
      final word =
          wordIndex < words.length &&
              words[wordIndex].start <= start &&
              words[wordIndex].end >= end
          ? words[wordIndex]
          : null;
      final h =
          highlightIndex < highlights.length &&
              highlights[highlightIndex].start <= start &&
              highlights[highlightIndex].end >= end
          ? highlights[highlightIndex]
          : null;
      final saved =
          word != null &&
          widget.savedWords.contains(
            word.group(0)!.toLowerCase().replaceAll('’', "'"),
          );
      final selected = word != null && word.start == _selected?.start;
      final marked =
          phraseStart >= 0 && start >= phraseStart && end <= phraseEnd;
      children.add(
        TextSpan(
          text: widget.text.substring(start, end),
          style: selected
              ? TextStyle(
                  backgroundColor: colors.primaryContainer,
                  decoration: TextDecoration.underline,
                )
              : saved
              ? TextStyle(
                  backgroundColor: colors.tertiaryContainer,
                  color: colors.onTertiaryContainer,
                  decoration: h != null ? TextDecoration.underline : null,
                )
              : h != null
              ? TextStyle(
                  decoration: TextDecoration.underline,
                  decorationColor: colors.primary,
                  decorationThickness: 1.25,
                )
              : marked
              ? widget.phraseStyle
              : null,
        ),
      );
    }
    return OverlayPortal(
      controller: _portal,
      overlayChildBuilder: _buildPopup,
      child: MouseRegion(
        // A stationary pointer must not open a lookup during navigation or auto-scroll.
        onHover: _hover,
        onExit: (_) {
          _cancelHover();
          _scheduleDismiss();
        },
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTapUp:
              widget.learningHighlights.isEmpty || widget.onLearningTap == null
              ? null
              : (event) {
                  final target = _learningAt(event.globalPosition);
                  if (target == null) {
                    widget.onPlainTap?.call();
                    return;
                  }
                  _hide();
                  widget.onLearningTap?.call(target);
                },
          onLongPressStart: (event) {
            final target = _targetAt(event.globalPosition);
            if (target != null) _show(target, pinned: true);
          },
          child: SelectionContainer.disabled(
            child: Text.rich(
              TextSpan(style: widget.style, children: children),
              key: _paragraph,
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildPopup(BuildContext context) {
    final target = _selected;
    if (target == null) return const SizedBox.shrink();
    final overlay =
        Overlay.of(context).context.findRenderObject()! as RenderBox;
    final word = target.bounds;
    final upper = overlay.globalToLocal(word.topLeft);
    final lower = overlay.globalToLocal(word.bottomLeft);

    return LayoutBuilder(
      builder: (context, constraints) {
        final padding = MediaQuery.paddingOf(context);
        final minX = padding.left + 8;
        final maxX = constraints.maxWidth - padding.right - 8;
        final minY = padding.top + 8;
        final maxY = constraints.maxHeight - padding.bottom - 8;
        if (maxX <= minX || maxY <= minY) return const SizedBox.shrink();
        final width = math.min(400.0, maxX - minX);
        final below = (lower.dy + 6).clamp(minY, maxY).toDouble();
        final above = (upper.dy - 6).clamp(minY, maxY).toDouble();
        final openBelow = maxY - below >= math.min(340, above - minY);
        final height = math.min(340.0, openBelow ? maxY - below : above - minY);
        return Stack(
          children: [
            Positioned(
              left: upper.dx.clamp(minX, maxX - width).toDouble(),
              top: openBelow ? below : null,
              bottom: openBelow ? null : constraints.maxHeight - above,
              width: width,
              child: TapRegion(
                onTapOutside: (_) => _hide(),
                child: MouseRegion(
                  onEnter: (_) {
                    _cancelHover();
                    _dismissTimer?.cancel();
                  },
                  onExit: (_) => _scheduleDismiss(),
                  child: Material(
                    elevation: 3,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(8),
                      side: BorderSide(
                        color: Theme.of(context).colorScheme.outlineVariant,
                      ),
                    ),
                    clipBehavior: Clip.antiAlias,
                    child: ConstrainedBox(
                      constraints: BoxConstraints(maxHeight: height),
                      child: DictionaryLookupPanel(
                        key: ValueKey(target.word),
                        word: target.word,
                        contextualMeaning: _meaningAt(target.start),
                        originalContext: widget.originalContext,
                        onClose: _hide,
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ],
        );
      },
    );
  }
}
