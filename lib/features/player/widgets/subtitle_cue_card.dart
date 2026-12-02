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
  final ValueChanged<LearningHighlight>? onLearningTap;

  @override
  Widget build(BuildContext context) {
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
    return Material(
      color: background,
      animationDuration: Duration.zero,
      borderRadius: BorderRadius.circular(8),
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
          borderRadius: BorderRadius.circular(8),
          child: Padding(
            padding: EdgeInsets.fromLTRB(
              4,
              style.spacing / 2,
              4,
              style.spacing / 2,
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                IconButton(
                  tooltip: playing ? '暫停本句' : '播放本句',
                  constraints: const BoxConstraints(
                    minWidth: 48,
                    minHeight: 48,
                  ),
                  onPressed: onPlay,
                  color: active ? colors.primary : colors.onSurfaceVariant,
                  icon: Icon(
                    playing ? Icons.pause_rounded : Icons.play_arrow_rounded,
                  ),
                ),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Padding(
                        padding: const EdgeInsets.only(top: 5, bottom: 2),
                        child: Text(
                          active
                              ? '$timeRange · ${playing ? '播放中' : '已暫停'}'
                              : timeRange,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: Theme.of(context).textTheme.bodySmall
                              ?.copyWith(
                                fontSize: 12,
                                fontWeight: FontWeight.w400,
                                color: colors.onSurfaceVariant,
                              ),
                        ),
                      ),
                      if (visibility == SubtitleVisibility.hidden)
                        const Text('字幕已遮蔽')
                      else ...[
                        if (showEnglish)
                          Padding(
                            padding: const EdgeInsets.only(top: 4),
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
                                    height: style.lineHeight,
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
                SizedBox(
                  width: 48,
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (onToggleTranslation != null)
                        IconButton(
                          tooltip: showChinese ? '隱藏本句翻譯' : '顯示本句翻譯',
                          onPressed: onToggleTranslation,
                          color: colors.onSurfaceVariant,
                          iconSize: 20,
                          icon: Icon(
                            showChinese
                                ? Icons.visibility_off_outlined
                                : Icons.translate_rounded,
                          ),
                        ),
                      if (showEnglish &&
                          learningHighlights.isNotEmpty &&
                          onLearningTap != null)
                        PopupMenuButton<LearningHighlight>(
                          tooltip: '本句學習重點',
                          icon: const Icon(
                            Icons.auto_stories_outlined,
                            size: 20,
                          ),
                          onSelected: onLearningTap,
                          itemBuilder: (_) => [
                            for (final h in {
                              for (final h in learningHighlights)
                                (h.itemId, h.occurrenceIndex): h,
                            }.values)
                              PopupMenuItem(value: h, child: Text(h.label)),
                          ],
                        ),
                      SizedBox(
                        height: EditorialSize.touch,
                        child: active
                            ? IconButton(
                                tooltip: bookmarked ? '移除收藏' : '收藏本句',
                                onPressed: onBookmark,
                                color: colors.onSurfaceVariant,
                                iconSize: 20,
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
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
