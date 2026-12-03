import 'package:material_ui/material_ui.dart';

import '../../../core/design_system/editorial_tokens.dart';
import '../../../core/design_system/editorial_typography.dart';

import '../../learning/domain/learning_session.dart';
import '../../dictionary/domain/original_word_context.dart';
import '../../dictionary/widgets/dictionary_word_text.dart';
import '../../subtitles/domain/subtitle_time.dart';
import '../../subtitles/domain/subtitle_timeline.dart';
import 'playback_time_label.dart';
import '../subtitle_style.dart';
import '../../learning_content/domain/learning_playback_index.dart';
import '../../learning_content/learning_content_repository.dart';

final class SubtitleCueCard extends StatelessWidget {
  const SubtitleCueCard({
    super.key,
    required this.line,
    this.style = const SubtitleStyle(),
    this.savedWords = const {},
    this.translationOverride = false,
    this.onToggleTranslation,
    this.originalContext,
    required this.offsetMs,
    required this.hasChineseTrack,
    required this.active,
    required this.playing,
    required this.visibility,
    required this.bookmarked,
    required this.onPlay,
    required this.onBookmark,
    this.dictionaryLookup,
    this.learningHighlights = const [],
    this.learningItems,
    this.onLearningTap,
  });

  final SubtitleLine line;
  final SubtitleStyle style;
  final Set<String> savedWords;
  final bool translationOverride;
  final VoidCallback? onToggleTranslation;
  final OriginalWordContext? originalContext;
  final int offsetMs;
  final bool hasChineseTrack;
  final bool active;
  final bool playing;
  final SubtitleVisibility visibility;
  final bool bookmarked;
  final VoidCallback onPlay;
  final VoidCallback onBookmark;
  final DictionaryLookupCoordinator? dictionaryLookup;
  final List<LearningHighlight> learningHighlights;
  final List<LearningHighlight>? learningItems;
  final ValueChanged<LearningHighlight>? onLearningTap;

  @override
  Widget build(BuildContext context) {
    final cueItems = learningItems ?? learningHighlights;
    final showEnglish =
        visibility == SubtitleVisibility.englishOnly ||
        visibility == SubtitleVisibility.bilingual;
    final showChinese =
        visibility == SubtitleVisibility.chineseOnly ||
        (visibility == SubtitleVisibility.bilingual && !translationOverride) ||
        (visibility == SubtitleVisibility.englishOnly && translationOverride);
    final cue = line.cue;
    final start = subtitleToAudioMs(
      cue.startMs,
      offsetMs,
    ).clamp(0, 9007199254740991).toInt();
    final end = subtitleToAudioMs(
      cue.endMs,
      offsetMs,
    ).clamp(0, 9007199254740991).toInt();
    final timeRange = '${playbackTimeLabel(start)} – ${playbackTimeLabel(end)}';
    final colors = Theme.of(context).colorScheme;
    final editorial = EditorialColors.of(context);
    final background = active ? editorial.activeSubtitle : editorial.background;
    final count = cueItems.map((h) => h.itemId).toSet().length;
    final controlStyle = IconButton.styleFrom(
      minimumSize: const Size(44, 44),
      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
      padding: EdgeInsets.zero,
    );
    return Material(
      color: background,
      animationDuration: Duration.zero,
      borderRadius: BorderRadius.circular(6),
      clipBehavior: Clip.antiAlias,
      child: DecoratedBox(
        decoration: BoxDecoration(
          border: Border(
            left: BorderSide(
              width: EditorialSize.rail,
              color: active ? editorial.primary : Colors.transparent,
            ),
          ),
        ),
        child: InkWell(
          onTap: onPlay,
          borderRadius: BorderRadius.circular(6),
          child: Padding(
            padding: EdgeInsets.fromLTRB(
              8,
              style.spacing / 4,
              8,
              style.spacing / 2,
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    IconButton(
                      tooltip: playing ? '暫停本句' : '播放本句',
                      style: controlStyle,
                      iconSize: 18,
                      onPressed: onPlay,
                      color: active ? colors.primary : colors.onSurfaceVariant,
                      icon: Icon(
                        playing
                            ? Icons.pause_rounded
                            : Icons.play_arrow_rounded,
                      ),
                    ),
                    Expanded(
                      child: Padding(
                        padding: const EdgeInsets.only(right: 2),
                        child: Text(
                          active
                              ? '$timeRange · ${playing ? '播放中' : '已暫停'}'
                              : timeRange,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: Theme.of(context).textTheme.bodySmall
                              ?.copyWith(
                                fontSize: 12,
                                height: 1.2,
                                fontWeight: active
                                    ? FontWeight.w500
                                    : FontWeight.w400,
                                color: colors.onSurfaceVariant,
                              ),
                        ),
                      ),
                    ),
                    if (onToggleTranslation != null)
                      IconButton(
                        tooltip: showChinese ? '隱藏本句翻譯' : '顯示本句翻譯',
                        onPressed: onToggleTranslation,
                        color: colors.onSurfaceVariant,
                        style: controlStyle,
                        iconSize: 18,
                        icon: Icon(
                          showChinese
                              ? Icons.visibility_off_outlined
                              : Icons.translate_rounded,
                        ),
                      ),
                    if (showEnglish &&
                        cueItems.isNotEmpty &&
                        onLearningTap != null)
                      PopupMenuButton<LearningHighlight>(
                        tooltip: '本句學習重點',
                        padding: EdgeInsets.zero,
                        onSelected: onLearningTap,
                        itemBuilder: (_) => [
                          PopupMenuItem<LearningHighlight>(
                            enabled: false,
                            child: Text(
                              '本句學習重點 · ${cueItems.map((h) => h.itemId).toSet().length} 項',
                            ),
                          ),
                          for (final h in {
                            for (final h in cueItems)
                              (h.itemId, h.occurrenceIndex): h,
                          }.values)
                            PopupMenuItem(
                              value: h,
                              child: Text(switch (h.kind) {
                                LearningItemKind.grammar => '文法：${h.label}',
                                LearningItemKind.sentenceAnalysis =>
                                  '長難句：${h.label}',
                                _ => h.label,
                              }),
                            ),
                        ],
                        child: ConstrainedBox(
                          constraints: const BoxConstraints(
                            minHeight: 44,
                            minWidth: 52,
                          ),
                          child: Center(
                            child: DecoratedBox(
                              decoration: BoxDecoration(
                                color: colors.primary.withValues(alpha: .08),
                                borderRadius: BorderRadius.circular(6),
                              ),
                              child: Padding(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 6,
                                  vertical: 4,
                                ),
                                child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Icon(
                                      Icons.auto_stories_outlined,
                                      size: 16,
                                      color: colors.primary,
                                    ),
                                    const SizedBox(width: 4),
                                    Text(
                                      '$count',
                                      style: Theme.of(context)
                                          .textTheme
                                          .labelSmall
                                          ?.copyWith(
                                            color: colors.primary,
                                            fontWeight: FontWeight.w500,
                                          ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                    SizedBox(
                      width: 44,
                      height: 44,
                      child: active
                          ? IconButton(
                              tooltip: bookmarked ? '移除收藏' : '收藏本句',
                              onPressed: onBookmark,
                              color: colors.onSurfaceVariant,
                              style: controlStyle,
                              iconSize: 18,
                              icon: Icon(
                                bookmarked
                                    ? Icons.bookmark
                                    : Icons.bookmark_border,
                              ),
                            )
                          : null,
                    ),
                  ],
                ),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 4),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      if (visibility == SubtitleVisibility.hidden)
                        const Text('字幕已遮蔽')
                      else ...[
                        if (showEnglish)
                          Padding(
                            padding: const EdgeInsets.only(top: 0),
                            child: DictionaryWordText(
                              text: line.english
                                  .replaceAll(RegExp(r'\s+'), ' ')
                                  .trim(),
                              coordinator: dictionaryLookup,
                              savedWords: savedWords,
                              learningHighlights: learningHighlights,
                              onLearningTap: onLearningTap,
                              onPlainTap: onPlay,
                              originalContext: originalContext,
                              style: EditorialTypography.english(
                                context,
                                size: style.englishSize,
                                useSerif: style.useSerif,
                                height: style.lineHeight,
                              ),
                            ),
                          ),
                        if (showChinese)
                          if (line.translations.isEmpty)
                            if (hasChineseTrack ||
                                visibility == SubtitleVisibility.chineseOnly)
                              const Padding(
                                padding: EdgeInsets.only(top: 4),
                                child: Text('未找到對應中文字幕'),
                              )
                            else
                              const SizedBox.shrink()
                          else
                            for (final translation in line.translations)
                              Padding(
                                padding: const EdgeInsets.only(top: 4),
                                child: Text(
                                  translation.text
                                      .replaceAll(RegExp(r'\s+'), ' ')
                                      .trim(),
                                  style: EditorialTypography.translation(
                                    context,
                                    size: style.chineseSize,
                                    height: style.lineHeight < 1.35
                                        ? 1.35
                                        : style.lineHeight,
                                    color: readableTranslation(
                                      editorial.textSecondary,
                                      background,
                                      style.translationOpacity,
                                    ),
                                  ),
                                ),
                              ),
                      ],
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
