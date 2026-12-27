import 'package:material_ui/material_ui.dart';

import '../domain/publication_filter.dart';
import '../domain/material_repository.dart';

final class LibraryPublicationFilterMenu extends StatelessWidget {
  const LibraryPublicationFilterMenu({
    super.key,
    required this.filter,
    required this.materials,
    required this.onChanged,
  });
  final PublicationFilter filter;
  final List<LearningMaterial> materials;
  final ValueChanged<PublicationFilter> onChanged;

  @override
  Widget build(BuildContext context) {
    final channels = <String, String>{
      for (final item in materials)
        if (item.sourceChannelId != null)
          item.sourceChannelId!:
              item.sourceChannelName ?? item.sourceChannelId!,
    };
    return PopupMenuButton<String>(
      tooltip: '影片日期與來源篩選',
      icon: Icon(
        Icons.filter_alt_outlined,
        color: filter.active ? Theme.of(context).colorScheme.primary : null,
      ),
      itemBuilder: (_) => [
        const PopupMenuItem(value: 'clear', child: Text('清除篩選與排序')),
        const PopupMenuItem(value: 'day:1', child: Text('最近 24 小時')),
        const PopupMenuItem(value: 'day:7', child: Text('最近 7 天')),
        const PopupMenuItem(value: 'day:30', child: Text('最近 30 天')),
        const PopupMenuItem(value: 'custom', child: Text('自訂日期範圍')),
        const PopupMenuItem(value: 'allDates', child: Text('所有日期（含未知）')),
        const PopupMenuDivider(),
        const PopupMenuItem(value: 'newest', child: Text('最新上傳優先')),
        const PopupMenuItem(value: 'oldest', child: Text('最早上傳優先')),
        const PopupMenuItem(value: 'library', child: Text('原始教材排序')),
        if (channels.isNotEmpty) const PopupMenuDivider(),
        if (channels.isNotEmpty)
          const PopupMenuItem(value: 'allChannels', child: Text('所有來源')),
        for (final entry in channels.entries)
          PopupMenuItem(
            value: 'channel:${entry.key}',
            child: Text(entry.value),
          ),
      ],
      onSelected: (value) async {
        if (value == 'clear') {
          onChanged(const PublicationFilter());
          return;
        }
        var days = filter.days;
        var start = filter.start;
        var end = filter.endExclusive;
        var channel = filter.channelId;
        var sort = filter.sort;
        if (value.startsWith('day:')) {
          days = int.parse(value.substring(4));
          start = null;
          end = null;
        } else if (value == 'custom') {
          final now = DateTime.now();
          final picked = await showDateRangePicker(
            context: context,
            firstDate: DateTime(2005),
            lastDate: DateTime(now.year, now.month, now.day),
          );
          if (picked == null || !context.mounted) return;
          days = null;
          start = picked.start;
          end = DateTime(picked.end.year, picked.end.month, picked.end.day + 1);
        } else if (value == 'allDates') {
          days = null;
          start = null;
          end = null;
        } else if (value.startsWith('channel:')) {
          channel = value.substring(8);
        } else if (value == 'allChannels') {
          channel = null;
        } else {
          sort = PublicationSort.values.byName(value);
        }
        onChanged(
          PublicationFilter(
            days: days,
            start: start,
            endExclusive: end,
            channelId: channel,
            sort: sort,
          ),
        );
      },
    );
  }
}
