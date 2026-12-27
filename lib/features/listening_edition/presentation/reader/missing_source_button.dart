import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../widgets/edition_widgets.dart';
import '../../domain/news_catalog.dart';
import '../../providers/news_view_model.dart';

/// Use the user's existing session. A missing or withdrawn source is never reconstructed.
class MissingSourceButton extends ConsumerStatefulWidget {
  const MissingSourceButton(this.targets, this.catalog, {super.key});
  final List<Article> targets, catalog;
  @override
  ConsumerState<MissingSourceButton> createState() => _MissingSourceState();
}

class _MissingSourceState extends ConsumerState<MissingSourceButton> {
  bool busy = false;
  final checked = <DateTime>{};
  @override
  Widget build(BuildContext context) {
    final ids = widget.catalog.map((e) => e.issue?.materialId).toSet();
    final missing = widget.targets
        .expand((a) => a.issue?.reviewLinks ?? const <ReviewLink>[])
        .where(
          (l) =>
              l.verified &&
              !ids.contains(l.sourceMaterialId) &&
              l.availableFrom != null &&
              !l.availableFrom!.isAfter(DateTime.now()),
        )
        .toList();
    if (missing.isEmpty) return const SizedBox.shrink();
    final dates =
        ref
            .read(newsProvider.notifier)
            .archiveDays
            .where(
              (day) =>
                  !checked.contains(day) &&
                  missing.any((l) {
                    final then = l.availableFrom!.toUtc().add(
                      const Duration(hours: 8),
                    );
                    final ago = DateTime.utc(then.year, then.month, then.day)
                        .difference(DateTime.utc(day.year, day.month, day.day))
                        .inDays;
                    return ago >= 1 && ago <= 3;
                  }),
            )
            .toList()
          ..sort((a, b) => b.compareTo(a));
    final day = dates.firstOrNull;
    if (day == null) {
      return Padding(
        padding: const EdgeInsets.only(top: 12),
        child: Text('部分原新聞目前無法取得，仍可收聽完整節目。', style: context.meta),
      );
    }
    return Align(
      alignment: Alignment.centerLeft,
      child: TextButton.icon(
        icon: const Icon(Icons.history),
        label: Text(busy ? '正在載入…' : '找回 ${day.month}/${day.day} 的新聞原句'),
        onPressed: busy
            ? null
            : () async {
                setState(() => busy = true);
                try {
                  await ref.read(newsProvider.notifier).loadDay(day);
                  checked.add(day);
                } catch (_) {
                  if (context.mounted) {
                    ScaffoldMessenger.of(context).showSnackBar(
                      const SnackBar(content: Text('這一期暫時無法載入，請稍後再試。')),
                    );
                  }
                } finally {
                  if (mounted) setState(() => busy = false);
                }
              },
      ),
    );
  }
}
