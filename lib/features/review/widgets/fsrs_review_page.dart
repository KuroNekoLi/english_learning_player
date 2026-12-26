import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../listening_edition/edition_widgets.dart';
import '../domain/fsrs_scheduler.dart';
import '../domain/review_models.dart';
import '../review_providers.dart';

typedef ReviewSubmitCallback =
    Future<void> Function(ReviewCard card, FsrsRating rating, bool assisted);

/// Focused FSRS-5 active recall screen with 4-grade interval previews.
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
  int _index = 0;
  int _recalled = 0;
  bool _revealed = false;
  bool _submitting = false;

  Future<void> _rate(FsrsRating rating) async {
    if (_submitting || _index >= widget.initialQueue.length) return;
    final card = widget.initialQueue[_index];
    setState(() => _submitting = true);
    try {
      if (widget.onSubmit != null) {
        await widget.onSubmit!(card, rating, _revealed);
      } else {
        await ref
            .read(reviewDashboardProvider.notifier)
            .submitRating(
              card: card,
              rating: rating,
              contextType: card.sourceKind.wire,
            );
      }
      if (!mounted) return;
      setState(() {
        if (rating != FsrsRating.again) _recalled++;
        _index++;
        _revealed = false;
      });
    } finally {
      if (mounted) setState(() => _submitting = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final total = widget.initialQueue.length;
    if (_index >= total) {
      return Scaffold(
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
                ],
              ),
            ),
          ),
        ),
      );
    }

    final card = widget.initialQueue[_index];
    final now = DateTime.now();
    final sourceLabel = switch ((card.sourceKind, card.hasOriginalAudio)) {
      (ReviewSourceKind.wordBank, true) => '單字原句',
      (ReviewSourceKind.wordBank, false) => 'TTS 語音備援',
      (_, true) => '新聞原音',
      (_, false) => '文字記憶卡',
    };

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
                Overline(sourceLabel),
                const SizedBox(height: 14),
                Text(card.term, style: context.serif(34, height: 1.18)),
                if (card.englishSentence.isNotEmpty) ...[
                  const SizedBox(height: 14),
                  Text(
                    card.englishSentence,
                    style: context.serif(20, height: 1.45),
                  ),
                ],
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
