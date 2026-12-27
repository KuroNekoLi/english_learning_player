import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../../core/analytics/analytics_service.dart';
import '../../../core/audio/speech_playback.dart';
import '../../../core/routing/app_deep_link.dart';
import '../../listening_edition/domain/edition.dart';
import '../../listening_edition/presentation/widgets/edition_widgets.dart';
import '../../listening_edition/domain/news_catalog.dart';
import '../../listening_edition/providers/news_view_model.dart';
import '../../listening_edition/presentation/widgets/share_card_sheet.dart';
import '../../listening_edition/domain/vocabulary.dart';
import '../../listening_edition/providers/practice_view_model.dart';
import '../domain/fsrs_scheduler.dart';
import '../domain/review_models.dart';
import '../review_providers.dart';

typedef ReviewSubmitCallback =
    Future<void> Function(
      ReviewCard card,
      FsrsRating rating,
      bool assisted,
      bool slowed,
    );

Clip? _resolveOriginalClip(ReviewCard card, List<Article> articles) {
  if (card.sourceKind == ReviewSourceKind.newsroomVocab) {
    for (final use in vocabulary(articles)) {
      if (use.key == card.sourceKey && use.article.playable) {
        return use.hit.clip;
      }
    }
    return null;
  }
  if (card.sourceKind == ReviewSourceKind.newsroomSentence) {
    for (final article in articles) {
      if (!article.playable) continue;
      for (var i = 0; i < article.story.lines.length; i++) {
        final clip = article.story.clip(i);
        if (clip.key == card.sourceKey) return clip;
      }
    }
  }
  return null;
}

/// Focused FSRS-5 active recall screen with live original-clip / 0.8× slow play,
/// explicit TTS fallback, and 4-grade interval previews.
class FsrsReviewPage extends ConsumerStatefulWidget {
  const FsrsReviewPage({
    super.key,
    required this.initialQueue,
    this.onSubmit,
    this.scheduler = const FsrsScheduler(),
  });

  final List<ReviewCard> initialQueue;
  final ReviewSubmitCallback? onSubmit;
  final FsrsScheduler scheduler;

  @override
  ConsumerState<FsrsReviewPage> createState() => _FsrsReviewPageState();
}

class _FsrsReviewPageState extends ConsumerState<FsrsReviewPage> {
  final Object _speechOwner = Object();
  late final SpeechPlayback _speech;
  late final PracticeViewModel _practice;
  bool _playedOriginal = false;
  int _index = 0;
  int _recalled = 0;
  bool _revealed = false;
  bool _slowed = false;
  bool _submitting = false;

  @override
  void initState() {
    super.initState();
    _speech = ref.read(speechPlaybackProvider);
    _practice = ref.read(practiceProvider.notifier);
  }

  void _stopAudio() {
    if (_playedOriginal) {
      _playedOriginal = false;
      _practice.resetPreview();
    }
    unawaited(_speech.stop(_speechOwner));
  }

  void _playOriginal(Clip clip, {required bool slow}) {
    unawaited(_speech.stop(_speechOwner));
    _playedOriginal = true;
    if (slow) setState(() => _slowed = true);
    _practice.review([clip], onceAt: slow ? 0.8 : 1.0);
  }

  void _speakTts(ReviewCard card) {
    final text = card.englishSentence.isNotEmpty
        ? card.englishSentence
        : card.term;
    if (text.trim().isEmpty) return;
    if (_playedOriginal) {
      _playedOriginal = false;
      _practice.resetPreview();
    }
    unawaited(_speech.speak(_speechOwner, text, 'en-US'));
  }

  @override
  void dispose() {
    _stopAudio();
    super.dispose();
  }

  Future<void> _rate(FsrsRating rating) async {
    if (_submitting || _index >= widget.initialQueue.length) return;
    final card = widget.initialQueue[_index];
    final wasSlowed = _slowed;
    final wasRevealed = _revealed;
    setState(() => _submitting = true);
    _stopAudio();
    try {
      if (widget.onSubmit != null) {
        await widget.onSubmit!(card, rating, wasRevealed, wasSlowed);
      } else {
        await ref
            .read(reviewDashboardProvider.notifier)
            .submitRating(
              card: card,
              rating: rating,
              contextType: card.sourceKind.wire,
              assisted: wasRevealed,
              slowed: wasSlowed,
            );
      }
      if (!mounted) return;
      final doneNow = _index + 1 >= widget.initialQueue.length;
      if (doneNow) {
        ref.read(analyticsServiceProvider).record(AnalyticsEvent.fsrsReviewDone);
      }
      setState(() {
        if (rating != FsrsRating.again) _recalled++;
        _index++;
        _revealed = false;
        _slowed = false;
      });
    } finally {
      if (mounted) setState(() => _submitting = false);
    }
  }

  Widget _buildAudioControls(ReviewCard card, Clip? originalClip) {
    if (originalClip != null) {
      return Wrap(
        spacing: 10,
        runSpacing: 8,
        children: [
          OutlinedButton.icon(
            key: const ValueKey('fsrs-play-original'),
            onPressed: () => _playOriginal(originalClip, slow: false),
            icon: const Icon(Icons.play_arrow_rounded, size: 18),
            label: const Text('重聽原音'),
          ),
          OutlinedButton.icon(
            key: const ValueKey('fsrs-play-slow'),
            onPressed: () => _playOriginal(originalClip, slow: true),
            icon: const Icon(Icons.slow_motion_video_rounded, size: 18),
            label: const Text('0.8× 慢放'),
          ),
        ],
      );
    }
    return Align(
      alignment: Alignment.centerLeft,
      child: OutlinedButton.icon(
        key: const ValueKey('fsrs-play-tts'),
        onPressed: () => _speakTts(card),
        icon: const Icon(Icons.volume_up_outlined, size: 18),
        label: const Text('朗讀發音 (TTS)'),
      ),
    );
  }

  Widget _buildCompleted(BuildContext context, int total) => Scaffold(
    appBar: AppBar(title: const Text('今日複習完成')),
    body: Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 460),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text('已完成 $total 張記憶卡', style: context.serif(28)),
              const SizedBox(height: 10),
              Text('這次記得 $_recalled / $total 張。', style: context.meta),
              const SizedBox(height: 24),
              ActionButton(
                '回到複習中心',
                Icons.check_rounded,
                () => Navigator.of(context).pop(),
              ),
              const SizedBox(height: 10),
              OutlinedButton.icon(
                onPressed: () => showShareCardSheet(
                  context,
                  title: '今日完成 $total 張英文記憶卡複習',
                  subtitle: '記得 $_recalled / $total 張 · FSRS-5 間隔複習',
                  highlights: [
                    for (final c in widget.initialQueue.take(3))
                      c.meaning.isEmpty ? c.term : '${c.term} — ${c.meaning}',
                  ],
                  shareUrl: const AppDeepLink(
                    kind: AppDeepLinkKind.today,
                    refSource: 'share_review',
                  ).canonicalUri(),
                ),
                icon: const Icon(Icons.share_outlined, size: 18),
                label: const Text('分享今日複習卡'),
              ),
            ],
          ),
        ),
      ),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final total = widget.initialQueue.length;
    if (_index >= total) return _buildCompleted(context, total);

    final card = widget.initialQueue[_index];
    final articles = ref.watch(newsProvider).asData?.value ?? const [];
    final originalClip = _resolveOriginalClip(card, articles);
    final now = DateTime.now();

    return Scaffold(
      appBar: AppBar(title: Text('FSRS 複習　${_index + 1} / $total')),
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 680),
            child: ListView(
              padding: const EdgeInsets.all(24),
              children: [
                LinearProgressIndicator(
                  value: total == 0 ? 0 : (_index + 1) / total,
                  minHeight: 4,
                  color: context.ink.primary,
                  backgroundColor: Theme.of(context).dividerColor,
                ),
                const SizedBox(height: 20),
                Overline(originalClip != null ? '新聞原音' : 'TTS 語音備援'),
                const SizedBox(height: 14),
                Text(card.term, style: context.serif(34, height: 1.18)),
                if (card.englishSentence.isNotEmpty) ...[
                  const SizedBox(height: 14),
                  Text(
                    card.englishSentence,
                    style: context.serif(20, height: 1.45),
                  ),
                ],
                const SizedBox(height: 16),
                _buildAudioControls(card, originalClip),
                const SizedBox(height: 24),
                if (!_revealed)
                  Align(
                    alignment: Alignment.centerLeft,
                    child: ActionButton(
                      '揭曉意思與翻譯',
                      Icons.visibility_outlined,
                      () => setState(() => _revealed = true),
                    ),
                  )
                else ...[
                  const Divider(height: 1),
                  const SizedBox(height: 16),
                  Text(
                    card.meaning.isNotEmpty ? card.meaning : '（無中文解釋）',
                    style: TextStyle(
                      fontSize: 18,
                      color: context.ink.primary,
                      fontWeight: FontWeight.w600,
                      height: 1.5,
                    ),
                  ),
                  if (card.chineseSentence.isNotEmpty) ...[
                    const SizedBox(height: 8),
                    Text(
                      card.chineseSentence,
                      style: context.meta.copyWith(fontSize: 16, height: 1.6),
                    ),
                  ],
                  const SizedBox(height: 28),
                  Text('這次記得怎麼樣？', style: context.meta),
                  const SizedBox(height: 10),
                  Wrap(
                    spacing: 10,
                    runSpacing: 10,
                    children: [
                      for (final rating in FsrsRating.values)
                        OutlinedButton(
                          key: ValueKey('fsrs-rate-${rating.name}'),
                          onPressed: _submitting ? null : () => _rate(rating),
                          child: Padding(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 4,
                              vertical: 6,
                            ),
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Text(rating.label),
                                Text(
                                  widget.scheduler.previewIntervalLabel(
                                    card.fsrs,
                                    rating,
                                    now,
                                  ),
                                  style: context.meta.copyWith(fontSize: 12),
                                ),
                              ],
                            ),
                          ),
                        ),
                    ],
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}
