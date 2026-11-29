import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/db/account_database_providers.dart';
import '../../../core/design_system/editorial_components.dart';
import '../../../core/design_system/editorial_typography.dart';
import '../playback_history_provider.dart';
import '../player_page.dart';

final class PlaybackHistoryPage extends ConsumerStatefulWidget {
  const PlaybackHistoryPage({super.key});

  @override
  ConsumerState<PlaybackHistoryPage> createState() =>
      _PlaybackHistoryPageState();
}

final class _PlaybackHistoryPageState
    extends ConsumerState<PlaybackHistoryPage> {
  bool _selecting = false;
  bool _removing = false;
  final _selected = <String>{};

  Future<void> _remove(Set<String> materialIds) async {
    if (_removing || materialIds.isEmpty) return;
    final owner = ref.read(accountScopeProvider);
    setState(() => _removing = true);
    try {
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: Text('刪除 ${materialIds.length} 筆播放紀錄？'),
          content: const Text('這會從此裝置的播放紀錄移除項目。你仍可在教材中繼續上次進度。'),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('取消'),
            ),
            TextButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('刪除'),
            ),
          ],
        ),
      );
      if (!mounted || confirmed != true) return;
      await ref.read(removePlaybackHistoryProvider)(owner, materialIds);
      if (mounted) _stopSelecting();
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(const SnackBar(content: Text('無法刪除播放紀錄，請稍後重試')));
      }
    } finally {
      if (mounted) setState(() => _removing = false);
    }
  }

  void _stopSelecting() => setState(() {
    _selected.clear();
    _selecting = false;
  });

  @override
  Widget build(BuildContext context) {
    ref.listen(accountScopeProvider, (previous, next) {
      if (previous?.ownerId != next.ownerId ||
          previous?.cloudUid != next.cloudUid) {
        _stopSelecting();
      }
    });
    final history = ref.watch(playbackHistoryProvider);
    final visibleIds = {
      for (final entry
          in history.asData?.value ?? const <PlaybackHistoryEntry>[])
        entry.material.id,
    };
    final selected = _selected.intersection(visibleIds);
    return Scaffold(
      appBar: AppBar(
        title: Text(_selecting ? '已選 ${selected.length} 筆' : '播放紀錄'),
        actions: _selecting
            ? [
                IconButton(
                  tooltip: '刪除所選紀錄',
                  onPressed: _removing || selected.isEmpty
                      ? null
                      : () => _remove(selected),
                  icon: const Icon(Icons.delete_outline),
                ),
                IconButton(
                  tooltip: '取消多選',
                  onPressed: _removing ? null : _stopSelecting,
                  icon: const Icon(Icons.close),
                ),
              ]
            : [
                if (visibleIds.isNotEmpty)
                  TextButton(
                    onPressed: _removing
                        ? null
                        : () => setState(() => _selecting = true),
                    child: const Text('多選'),
                  ),
              ],
      ),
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
                          selecting: _selecting,
                          selected: selected,
                          onSelect: _removing
                              ? null
                              : (id) => setState(() {
                                  if (!_selected.add(id)) _selected.remove(id);
                                }),
                          onRemove: _removing ? null : (id) => _remove({id}),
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
    this.selecting = false,
    this.selected = const {},
    this.onSelect,
    this.onRemove,
  });

  final List<PlaybackHistoryEntry> entries;
  final ValueChanged<PlaybackHistoryEntry> onPlay;
  final bool selecting;
  final Set<String> selected;
  final ValueChanged<String>? onSelect;
  final ValueChanged<String>? onRemove;

  @override
  Widget build(BuildContext context) => ListView.builder(
    padding: const EdgeInsets.all(16),
    itemCount: entries.length,
    itemBuilder: (context, index) {
      final entry = entries[index];
      final id = entry.material.id;
      final toggle = onSelect == null ? null : () => onSelect!(id);
      return EditorialListRow(
        child: ListTile(
          minVerticalPadding: 12,
          leading: selecting
              ? Checkbox(
                  value: selected.contains(id),
                  semanticLabel: entry.material.title,
                  onChanged: toggle == null ? null : (_) => toggle(),
                )
              : const Icon(Icons.history),
          title: Text(
            entry.material.title,
            style: EditorialTypography.english(context, size: 17),
          ),
          subtitle: Text(
            '最近播放 ${_date(entry.position.lastPlayedAtMs)} · '
            '上次位置 ${_time(entry.position.positionMs)}',
          ),
          trailing: selecting
              ? null
              : onRemove == null
              ? const Icon(Icons.play_arrow)
              : PopupMenuButton<String>(
                  tooltip: '播放紀錄選項',
                  onSelected: (_) => onRemove!(id),
                  itemBuilder: (context) => const [
                    PopupMenuItem(value: 'remove', child: Text('刪除紀錄')),
                  ],
                ),
          onTap: selecting ? toggle : () => onPlay(entry),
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
