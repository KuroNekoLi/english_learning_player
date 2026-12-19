import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../../core/db/account_database_providers.dart';
import '../../library/library_view_model.dart';
import '../../player/player_page.dart';
import '../edition_widgets.dart';
import '../edition_view_model.dart';
import '../practice_view_model.dart';
import 'news_catalog.dart';
import 'news_widgets.dart';
import 'gap_page.dart';

class ReaderPage extends ConsumerStatefulWidget {
  const ReaderPage(this.article, {super.key, this.index});
  final Article article;
  final int? index;
  @override
  ConsumerState<ReaderPage> createState() => _ReaderState();
}

class _ReaderState extends ConsumerState<ReaderPage> {
  Article get a => widget.article;
  late final keys = List.generate(a.story.lines.length, (_) => GlobalKey());
  late int active;
  int language = 0;
  bool continuous = false;
  final scroll = ScrollController();
  @override
  void initState() {
    super.initState();
    active = widget.index ?? ref.read(editionProvider).start(a.story);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && active > 0) _follow(active);
    });
  }

  @override
  void dispose() {
    scroll.dispose();
    super.dispose();
  }

  void _follow(int i) {
    final row = keys[i].currentContext;
    if (row != null) {
      Scrollable.ensureVisible(
        row,
        alignment: .15,
        duration: const Duration(milliseconds: 220),
      );
    }
  }

  void _play(int i) {
    setState(() => active = i);
    final vm = ref.read(practiceProvider.notifier);
    if (a.playable) {
      vm.open(a.story, index: i, continuous: continuous);
    } else {
      ref.read(editionProvider.notifier).checkpoint(a.story.clip(i));
    }
    _follow(i);
  }

  @override
  Widget build(BuildContext context) {
    ref.listen(practiceProvider, (old, next) {
      if (next.queue.isEmpty ||
          next.review ||
          next.story.id != a.id ||
          next.at == active) {
        return;
      }
      setState(() => active = next.at);
      _follow(active);
    });
    final compact = MediaQuery.sizeOf(context).width < 690 || context.largeType;
    return Scaffold(
      appBar: AppBar(
        leading: IconButton(
          tooltip: '返回',
          onPressed: () => Navigator.pop(context),
          icon: const Icon(Icons.arrow_back),
        ),
        title: Text(
          a.story.title,
          style: context.serif(22),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
        actions: [
          TextButton(
            onPressed: () => pushNews(context, ref, GapPage(a, active)),
            child: const Text('原句填空'),
          ),
          if (a.video.isNotEmpty)
            IconButton(
              tooltip: a.issue == null
                  ? '在 YouTube 開啟原片'
                  : '在 YouTube 開啟原片　${a.issue!.original}',
              icon: const Icon(Icons.open_in_new),
              onPressed: () => launchUrl(
                Uri.https('www.youtube.com', '/watch', {
                  'v': a.video,
                  't': '${a.starts[active] ~/ 1000}s',
                }),
              ),
            ),
          SaveButton(a.story.key),
        ],
      ),
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 900),
            child: Column(
              children: [
                const Divider(height: 1),
                Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 14,
                    vertical: 4,
                  ),
                  child: Wrap(
                    alignment: WrapAlignment.spaceBetween,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    spacing: 16,
                    children: [
                      Wrap(
                        spacing: 6,
                        children: [
                          for (final (i, label) in [
                            '雙語',
                            '英文',
                            a.playable ? '盲聽' : '中文',
                          ].indexed)
                            ModeButton(
                              label,
                              language == i,
                              () => setState(() => language = i),
                            ),
                        ],
                      ),
                      if (!compact)
                        Text(
                          '${a.story.category}    /    ${a.duration}    /    ${keys.length} 段',
                          style: context.meta,
                        ),
                      if (a.playable)
                        TextButton.icon(
                          onPressed: () {
                            setState(() => continuous = !continuous);
                            final p = ref.read(practiceProvider);
                            if (p.queue.isEmpty ||
                                p.review ||
                                p.story.id != a.id) {
                              _play(active);
                            } else if (p.continuous != continuous) {
                              ref.read(practiceProvider.notifier).continuous();
                            }
                          },
                          icon: Icon(
                            continuous
                                ? Icons.playlist_play
                                : Icons.repeat_one_outlined,
                          ),
                          label: Text(continuous ? '連播中' : '逐句播放'),
                        )
                      else if (a.source != null)
                        TextButton.icon(
                          onPressed: () => listenAtCue(context, ref, a, active),
                          icon: const Icon(Icons.headphones),
                          label: const Text('從這句精聽'),
                        )
                      else
                        Text('純字幕', style: context.meta),
                    ],
                  ),
                ),
                const Divider(height: 1),
                Expanded(
                  child: SingleChildScrollView(
                    controller: scroll,
                    child: Column(
                      children: [
                        for (int i = 0; i < keys.length; i++) _cue(i, compact),
                      ],
                    ),
                  ),
                ),
                const Divider(height: 1),
                _controls(),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _controls() {
    final p = ref.watch(practiceProvider);
    final connected = p.queue.isNotEmpty && !p.review && p.story.id == a.id;
    final playing =
        ref.watch(
          playbackProvider.select((v) => v.asData?.value.playing == true),
        ) &&
        connected;
    final vm = ref.read(practiceProvider.notifier);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Wrap(
        alignment: WrapAlignment.center,
        crossAxisAlignment: WrapCrossAlignment.center,
        spacing: 6,
        children: [
          if (a.playable)
            TextButton(onPressed: vm.speed, child: Text('${p.speed}×')),
          IconButton(
            tooltip: '上一句',
            onPressed: active == 0 ? null : () => _play(active - 1),
            icon: const Icon(Icons.skip_previous_rounded),
          ),
          if (a.playable)
            IconButton.filled(
              style: IconButton.styleFrom(
                backgroundColor: context.ink.primary,
                foregroundColor: context.ink.onPrimary,
              ),
              tooltip: playing ? '暫停' : '播放這句',
              onPressed: () => connected ? vm.toggle() : _play(active),
              icon: Icon(
                playing ? Icons.pause_rounded : Icons.play_arrow_rounded,
                size: 30,
              ),
            ),
          IconButton(
            tooltip: '下一句',
            onPressed: active + 1 == keys.length
                ? null
                : () => _play(active + 1),
            icon: const Icon(Icons.skip_next_rounded),
          ),
          if (a.playable)
            IconButton(
              tooltip: connected && p.repeat ? '結束循環' : '單句循環',
              onPressed: () {
                setState(() => continuous = false);
                if (!connected) {
                  _play(active);
                }
                vm.loop();
              },
              icon: Icon(
                connected && p.repeat ? Icons.repeat_one_on : Icons.repeat_one,
              ),
            ),
          TextButton(
            onPressed: () => _follow(active),
            child: Text(
              connected && p.error ? '播放失敗' : '${active + 1} / ${keys.length}',
            ),
          ),
        ],
      ),
    );
  }

  Widget _cue(int i, bool small) {
    final line = a.story.lines[i];
    final focused = active == i;
    final hidden = language == 2 && a.playable;
    return Material(
      key: keys[i],
      color: focused ? context.ink.activeSubtitle : context.ink.background,
      child: InkWell(
        onTap: () => _play(i),
        child: Padding(
          padding: EdgeInsets.fromLTRB(small ? 14 : 24, 16, 8, 16),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (!small) ...[
                SizedBox(
                  width: 68,
                  child: Text(clock(a.starts[i]), style: context.meta),
                ),
                const SizedBox(width: 10),
              ],
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (small) Text(clock(a.starts[i]), style: context.meta),
                    if (hidden)
                      Text(
                        focused ? '輕點重聽，再切換英文核對' : '點一下聽這句',
                        style: context.meta,
                      )
                    else ...[
                      if (language != 2)
                        QuoteText(
                          line.english,
                          size: small ? 20 : 23,
                          phrase: focused ? line.phrase : '',
                        ),
                      if (language != 1)
                        Padding(
                          padding: const EdgeInsets.only(top: 6),
                          child: Text(
                            line.chinese,
                            style: context.meta.copyWith(
                              fontSize: 16,
                              height: 1.6,
                            ),
                          ),
                        ),
                      if (focused && language == 0 && line.note.isNotEmpty)
                        Padding(
                          padding: const EdgeInsets.only(top: 12),
                          child: Text(
                            line.note,
                            style: TextStyle(
                              color: context.ink.primary,
                              height: 1.6,
                            ),
                          ),
                        ),
                    ],
                  ],
                ),
              ),
              SaveButton(a.story.clip(i).key, sentence: true),
            ],
          ),
        ),
      ),
    );
  }
}

void listenAtCue(BuildContext context, WidgetRef ref, Article a, int active) {
  final source = a.source!;
  final owner = ref.read(accountScopeProvider).ownerId;
  final item = ref
      .read(libraryViewModelProvider)
      .asData
      ?.value
      .where(
        (m) =>
            m.ownerId == owner &&
            m.id == source.materialId &&
            m.hasOfflineAudio,
      )
      .firstOrNull;
  if (item == null || ref.read(localResetGateProvider)) {
    ScaffoldMessenger.of(context)
        .showSnackBar(const SnackBar(content: Text('找不到本機音訊，請回教材庫確認下載狀態。')));
    return;
  }
  Navigator.of(context).push(
    MaterialPageRoute<void>(
      builder: (_) => PlayerPage(
        material: item,
        initialCueId: source.cues[active],
        autoplay: true,
      ),
    ),
  );
}
