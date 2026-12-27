import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../providers/edition_view_model.dart';
import '../widgets/edition_widgets.dart';
import '../../domain/vocabulary.dart';

class TermBookmark extends ConsumerWidget {
  const TermBookmark(this.use, {super.key});
  final WordUse use;
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final saved = ref.watch(
      editionProvider.select((j) => j.saved.contains(use.key)),
    );
    return IconButton(
      tooltip: saved ? '從複習移除 ${use.term}' : '加入複習 ${use.term}',
      icon: Icon(
        saved ? Icons.bookmark_rounded : Icons.bookmark_border_rounded,
      ),
      color: context.ink.primary,
      onPressed: () => ref.read(editionProvider.notifier).bookmark(use.key),
    );
  }
}
