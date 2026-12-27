import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../../core/content/content_ref.dart';
import '../../../core/account/account_scope_providers.dart';
import '../domain/dictionary_word_normalizer.dart';
import '../domain/word_occurrence.dart';
import '../services/vocabulary_query_providers.dart';
import 'vocabulary_audio_button.dart';

/// Only mounted on a saved-word detail route. No list-wide remote queries.
final class VocabularyOccurrencesPanel extends ConsumerStatefulWidget {
  const VocabularyOccurrencesPanel({super.key, required this.word});
  final String word;
  @override
  ConsumerState<VocabularyOccurrencesPanel> createState() => _PanelState();
}

final class _PanelState extends ConsumerState<VocabularyOccurrencesPanel> {
  int _filter = 0;
  @override
  Widget build(BuildContext context) {
    final account = ref.watch(accountScopeProvider);
    final lemma = normalizeOriginalContextWord(widget.word);
    if (lemma.isEmpty || !ref.watch(vocabularyVNextEnabledProvider)) {
      return const SizedBox.shrink();
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const SizedBox(height: 16),
        Text('教材原音例句', style: Theme.of(context).textTheme.titleMedium),
        Wrap(
          spacing: 8,
          children: [
            for (final (i, label) in ['全部', '平台教材', '我的教材'].indexed)
              ChoiceChip(
                label: Text(label),
                selected: _filter == i,
                onSelected: (_) => setState(() => _filter = i),
              ),
          ],
        ),
        for (final scope in ContentScope.values)
          if (_filter == 0 ||
              (_filter == 1 && scope == ContentScope.platform) ||
              (_filter == 2 && scope == ContentScope.private))
            _OccurrenceScopePage(
              key: ValueKey((account.ownerId, account.cloudUid, lemma, scope)),
              word: lemma,
              scope: scope,
              ownerId: account.ownerId,
              cloudUid: account.cloudUid,
            ),
        const Divider(),
      ],
    );
  }
}

final class _OccurrenceScopePage extends ConsumerStatefulWidget {
  const _OccurrenceScopePage({
    super.key,
    required this.word,
    required this.scope,
    required this.ownerId,
    required this.cloudUid,
  });
  final String word, ownerId, cloudUid;
  final ContentScope scope;
  @override
  ConsumerState<_OccurrenceScopePage> createState() => _ScopePageState();
}

final class _ScopePageState extends ConsumerState<_OccurrenceScopePage> {
  String? _cursor;
  final _previous = <String?>[];
  @override
  Widget build(BuildContext context) {
    final request = (
      ownerId: widget.ownerId,
      cloudUid: widget.cloudUid,
      word: widget.word,
      scope: widget.scope,
      cursor: _cursor,
    );
    final provider = vocabularyPageProvider(request);
    final result = ref.watch(provider);
    final label = widget.scope == ContentScope.platform ? '平台教材' : '我的教材';
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const SizedBox(height: 12),
        Text(label, style: Theme.of(context).textTheme.labelLarge),
        result.when(
          skipLoadingOnReload: false,
          skipLoadingOnRefresh: false,
          loading: () => const LinearProgressIndicator(),
          error: (_, _) => TextButton(
            onPressed: () => ref.invalidate(provider),
            child: const Text('例句暫時無法取得，重試'),
          ),
          data: (page) {
            if (page == null) return const Text('未啟用雲端例句，仍可查看既有本機例句。');
            return Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (page.entries.isEmpty)
                  Text(
                    page.nextCursor == null ? '此頁沒有可用例句' : '此頁沒有可用例句，可繼續搜尋。',
                  ),
                for (final item in page.entries)
                  _OccurrenceTile(
                    key: ValueKey(item.occurrence.key),
                    title: item.title,
                    occurrence: item.occurrence,
                    ownerId: widget.ownerId,
                    cloudUid: widget.cloudUid,
                  ),
                Wrap(
                  spacing: 8,
                  children: [
                    if (_previous.isNotEmpty)
                      TextButton(
                        onPressed: () =>
                            setState(() => _cursor = _previous.removeLast()),
                        child: const Text('上一頁'),
                      ),
                    if (page.nextCursor != null)
                      TextButton(
                        onPressed: () => setState(() {
                          _previous.add(_cursor);
                          _cursor = page.nextCursor;
                        }),
                        child: const Text('下一頁'),
                      ),
                  ],
                ),
              ],
            );
          },
        ),
      ],
    );
  }
}

final class _OccurrenceTile extends ConsumerStatefulWidget {
  const _OccurrenceTile({
    super.key,
    required this.title,
    required this.occurrence,
    required this.ownerId,
    required this.cloudUid,
  });
  final String title, ownerId, cloudUid;
  final WordOccurrence occurrence;
  @override
  ConsumerState<_OccurrenceTile> createState() => _OccurrenceTileState();
}

final class _OccurrenceTileState extends ConsumerState<_OccurrenceTile> {
  bool _expanded = false;
  String time(int ms) {
    final seconds = ms ~/ 1000;
    return '${seconds ~/ 60}:${(seconds % 60).toString().padLeft(2, '0')}';
  }

  @override
  Widget build(BuildContext context) {
    final request = (
      ownerId: widget.ownerId,
      cloudUid: widget.cloudUid,
      occurrence: widget.occurrence,
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        ListTile(
          contentPadding: EdgeInsets.zero,
          title: Text(
            widget.title,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
          ),
          subtitle: Text(
            '${time(widget.occurrence.startMs)} – ${time(widget.occurrence.endMs)}',
          ),
          trailing: Icon(_expanded ? Icons.expand_less : Icons.expand_more),
          onTap: () => setState(() => _expanded = !_expanded),
        ),
        if (_expanded)
          ref
              .watch(vocabularySegmentProvider(request))
              .when(
                skipLoadingOnReload: false,
                skipLoadingOnRefresh: false,
                loading: () => const LinearProgressIndicator(),
                error: (_, _) => TextButton(
                  onPressed: () =>
                      ref.invalidate(vocabularySegmentProvider(request)),
                  child: const Text('原句暫時無法取得，重試'),
                ),
                data: (segment) => segment == null
                    ? const Text('原句無法取得')
                    : Padding(
                        padding: const EdgeInsets.only(bottom: 12),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(segment.english),
                            for (final text in segment.translations)
                              Text(
                                text,
                                style: Theme.of(context).textTheme.bodySmall,
                              ),
                            VocabularyAudioButton(request: request),
                          ],
                        ),
                      ),
              ),
      ],
    );
  }
}
