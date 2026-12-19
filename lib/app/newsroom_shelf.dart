import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../core/db/account_database_providers.dart';
import '../features/library/library_view_model.dart';
import '../features/listening_edition/edition_widgets.dart';
import '../features/listening_edition/news/library_reading.dart';
import '../features/listening_edition/news/news_widgets.dart';
import '../features/listening_edition/news/reader_page.dart';
import 'cloud_material_retrieval_route.dart';

class NewsroomShelf extends ConsumerWidget {
  const NewsroomShelf({
    super.key,
    required this.onLibrary,
    required this.onCloud,
  });
  final VoidCallback onLibrary, onCloud;
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final scope = ref.watch(accountScopeProvider);
    final library = ref.watch(libraryViewModelProvider);
    final items = recentAudio(library.asData?.value ?? [], scope.ownerId);
    final readings = ref.watch(readingsProvider).asData?.value ?? [];
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Wrap(
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Text(
                items.isEmpty ? '從自己的教材開始' : '最近加入',
                style: context.serif(23),
              ),
              Wrap(
                children: [
                  TextButton.icon(
                    onPressed: onLibrary,
                    icon: const Icon(Icons.library_books_outlined),
                    label: const Text('我的教材庫'),
                  ),
                  TextButton.icon(
                    onPressed: onCloud,
                    icon: const Icon(Icons.cloud_outlined),
                    label: const Text('探索雲端教材'),
                  ),
                ],
              ),
            ],
          ),
          if (library.hasError) const Text('暫時無法讀取教材庫，仍可使用本期選讀。'),
          for (final (i, item) in items.take(3).indexed)
            Builder(
              builder: (context) {
                final reading = readings
                    .where((a) => a.source?.materialId == item.id)
                    .firstOrNull;
                return Column(
                  children: [
                    const Divider(height: 1),
                    Row(
                      children: [
                        Text(
                          '0${i + 1}',
                          style: context
                              .serif(20)
                              .copyWith(color: context.ink.primary),
                        ),
                        const SizedBox(width: 14),
                        Expanded(
                          child: InkWell(
                            onTap: () => reading == null
                                ? openCloudMaterialPlayer(context, item)
                                : pushNews(context, ref, ReaderPage(reading)),
                            child: Padding(
                              padding: const EdgeInsets.symmetric(vertical: 12),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    item.title,
                                    style: context.serif(21),
                                    maxLines: 2,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                  Text(
                                    [
                                      if (item.sourceChannelName != null)
                                        item.sourceChannelName!,
                                      reading == null
                                          ? '開啟精聽'
                                          : '雙語選讀　·　${reading.story.lines.length} 句',
                                    ].join('　/　'),
                                    style: context.meta,
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                        IconButton(
                          tooltip: '開啟播放器',
                          icon: const Icon(Icons.headphones_outlined),
                          onPressed: () =>
                              openCloudMaterialPlayer(context, item),
                        ),
                      ],
                    ),
                  ],
                );
              },
            ),
        ],
      ),
    );
  }
}
