import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/design_system/editorial_components.dart';
import '../../../core/design_system/editorial_typography.dart';
import '../playback_history_provider.dart';
import '../player_page.dart';

final class PlaybackHistoryPage extends ConsumerWidget {
  const PlaybackHistoryPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final history = ref.watch(playbackHistoryProvider);
    return Scaffold(
      appBar: AppBar(title: const Text('播放紀錄')),
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 920),
          child: history.when(
            loading: () => const Center(child: CircularProgressIndicator()),
            error: (_, _) => Center(
              child: TextButton(
                onPressed: () => ref.invalidate(playbackHistoryProvider),
                child: const Text('無法讀取播放紀錄，重試'),
              ),
            ),
            data: (entries) => entries.isEmpty
                ? const Center(child: Text('尚無播放紀錄'))
                : Column(
                    children: [
                      const EditorialPageHeading(
                        eyebrow: 'LISTENING HISTORY',
                        title: '最近播放',
                      ),
                      Expanded(
                        child: PlaybackHistoryList(
                          entries: entries,
                          onPlay: (entry) => Navigator.of(context).push(
                            MaterialPageRoute<void>(
                              builder: (_) => PlayerPage(
                                material: entry.material,
                                autoplay: true,
                              ),
                            ),
                          ),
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

final class PlaybackHistoryList extends StatelessWidget {
  const PlaybackHistoryList({
    super.key,
    required this.entries,
    required this.onPlay,
  });

  final List<PlaybackHistoryEntry> entries;
  final ValueChanged<PlaybackHistoryEntry> onPlay;

  @override
  Widget build(BuildContext context) => ListView.builder(
    padding: const EdgeInsets.all(16),
    itemCount: entries.length,
    itemBuilder: (context, index) {
      final entry = entries[index];
      return EditorialListRow(
        child: ListTile(
          minVerticalPadding: 12,
          leading: const Icon(Icons.history),
          title: Text(
            entry.material.title,
            style: EditorialTypography.english(context, size: 17),
          ),
          subtitle: Text(
            '最近播放 ${_date(entry.position.lastPlayedAtMs)} · '
            '上次位置 ${_time(entry.position.positionMs)}',
          ),
          trailing: const Icon(Icons.play_arrow),
          onTap: () => onPlay(entry),
        ),
      );
    },
  );

  static String _date(int timestamp) {
    final value = DateTime.fromMillisecondsSinceEpoch(timestamp).toLocal();
    return '${value.year}/${value.month.toString().padLeft(2, '0')}/'
        '${value.day.toString().padLeft(2, '0')} '
        '${value.hour.toString().padLeft(2, '0')}:'
        '${value.minute.toString().padLeft(2, '0')}';
  }

  static String _time(int milliseconds) {
    final seconds = milliseconds ~/ 1000;
    final hours = seconds ~/ 3600;
    final minutes = (seconds % 3600) ~/ 60;
    final remainder = seconds % 60;
    if (hours > 0) {
      return '${hours.toString().padLeft(2, '0')}:'
          '${minutes.toString().padLeft(2, '0')}:'
          '${remainder.toString().padLeft(2, '0')}';
    }
    return '${minutes.toString().padLeft(2, '0')}:'
        '${remainder.toString().padLeft(2, '0')}';
  }
}
