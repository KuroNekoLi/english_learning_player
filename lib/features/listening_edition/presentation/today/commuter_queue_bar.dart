import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../../../core/audio/audio_engine.dart';
import '../../../learning/domain/learning_session.dart';
import '../../../player/player_view_model.dart';
import '../widgets/edition_widgets.dart';
import '../../providers/commuter_playlist.dart';
import '../../domain/daily_catalog.dart';
import '../../domain/news_catalog.dart';

/// Compact banner inside `ReaderPage` that tracks the active daily commuter
/// playlist and auto-advances once when playback completes.
class CommuterQueueBar extends ConsumerStatefulWidget {
  const CommuterQueueBar({super.key, required this.article, this.onAdvance});
  final Article article;
  final ValueChanged<DailyEntry>? onAdvance;

  @override
  ConsumerState<CommuterQueueBar> createState() => _CommuterQueueBarState();
}

class _CommuterQueueBarState extends ConsumerState<CommuterQueueBar> {
  bool _advanced = false;
  AudioProcessingState? _lastProcessing;

  void _advanceToNext() {
    if (_advanced || !mounted) return;
    _advanced = true;
    final next = ref.read(commuterQueueProvider.notifier).advance();
    if (next != null && widget.onAdvance != null) {
      widget.onAdvance!(next);
      return;
    }
    ScaffoldMessenger.of(context)
        .showSnackBar(const SnackBar(content: Text('連播結束，可以回到「複習」重聽收藏的句子。')));
  }

  @override
  Widget build(BuildContext context) {
    final queue = ref.watch(commuterQueueProvider);
    if (!queue.matchesArticle(widget.article)) return const SizedBox.shrink();

    ref.listen<PlayerViewState>(playerViewModelProvider, (prev, next) {
      final matches =
          next.material != null &&
          (widget.article.issue != null
              ? next.material!.id == widget.article.issue!.materialId
              : next.material!.title == widget.article.story.title);
      if (!matches) return;
      final state = next.playback?.processingState;
      final looping = next.learning?.playbackMode == CuePlaybackMode.repeatCue;
      final justCompleted =
          state == AudioProcessingState.completed &&
          _lastProcessing != AudioProcessingState.completed;
      _lastProcessing = state;
      if (justCompleted && !looping) {
        WidgetsBinding.instance.addPostFrameCallback((_) => _advanceToNext());
      }
    });

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
      decoration: BoxDecoration(
        color: context.ink.activeSubtitle,
        border: Border(
          bottom: BorderSide(color: Theme.of(context).dividerColor),
        ),
      ),
      child: Row(
        children: [
          Icon(Icons.headphones_rounded, size: 16, color: context.ink.primary),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              '今日通勤連播 · 第 ${queue.currentIndex + 1} / ${queue.items.length} 篇',
              style: context.meta.copyWith(color: context.ink.primary),
              overflow: TextOverflow.ellipsis,
            ),
          ),
          if (queue.hasNext)
            TextButton(onPressed: _advanceToNext, child: const Text('下一篇')),
          IconButton(
            tooltip: '結束連播',
            visualDensity: VisualDensity.compact,
            icon: const Icon(Icons.close, size: 18),
            onPressed: () => ref.read(commuterQueueProvider.notifier).stop(),
          ),
        ],
      ),
    );
  }
}
