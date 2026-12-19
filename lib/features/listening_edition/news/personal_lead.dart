import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../edition_view_model.dart';
import '../edition_widgets.dart';
import 'news_catalog.dart';
import 'news_widgets.dart';
import 'reader_page.dart';

/// A real line from the newest local recording, never a generated summary.
class PersonalLead extends ConsumerWidget {
  const PersonalLead(this.article, {super.key});
  final Article article;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final story = article.story;
    final journal = ref.watch(editionProvider);
    final index = journal.start(story);
    final line = story.lines[index];
    final short = MediaQuery.sizeOf(context).width < 720 || context.largeType;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Overline('我的精聽　 /　 ${story.title}　 /　 ${clock(article.starts[index])}'),
        const SizedBox(height: 14),
        Text(
          '“${line.english}”',
          style: context.serif(short ? 28 : 38, height: 1.14),
          maxLines: 3,
          overflow: TextOverflow.ellipsis,
        ),
        const SizedBox(height: 10),
        Text(
          line.chinese,
          style: context.meta.copyWith(fontSize: 16),
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
        ),
        const SizedBox(height: 18),
        Wrap(
          spacing: 12,
          runSpacing: 6,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            ActionButton(
              '從這句精聽',
              Icons.headphones,
              () => listenAtCue(context, ref, article, index),
            ),
            TextButton(
              onPressed: () =>
                  pushNews(context, ref, ReaderPage(article, index: index)),
              child: const Text('讀雙語稿'),
            ),
            SaveButton(story.clip(index).key, sentence: true),
          ],
        ),
      ],
    );
  }
}
