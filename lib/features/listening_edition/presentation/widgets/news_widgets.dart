import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../domain/edition.dart';
import 'edition_widgets.dart';
import '../../providers/practice_view_model.dart';
import '../../domain/news_catalog.dart';
import '../../providers/news_view_model.dart';

class Cover extends StatelessWidget {
  const Cover(this.article, {super.key, this.ratio = 1.7});
  final Article article;
  final double ratio;
  @override
  Widget build(BuildContext context) {
    final id = article.id;
    final info = article.issue;
    final tile = info != null && RegExp(r'^topic:[0-3]$').hasMatch(info.cover)
        ? int.parse(info.cover.substring(6))
        : null;
    if (info != null && tile == null) {
      Widget placeholder() => ColoredBox(
        color: context.ink.activeSubtitle,
        child: Center(
          child: Text(article.story.category, style: context.serif(25)),
        ),
      );
      if (article.story.cloudMaterialId != null) {
        final url = Uri.tryParse(info.cloudCover ?? '');
        return AspectRatio(
          aspectRatio: ratio,
          child: url?.scheme == 'https' && url?.host == 'storage.googleapis.com'
              ? Image.network(
                  url.toString(),
                  fit: BoxFit.cover,
                  excludeFromSemantics: true,
                  errorBuilder: (_, _, _) => placeholder(),
                )
              : placeholder(),
        );
      }
      if (info.editionId.isNotEmpty && info.cover.isNotEmpty) {
        final uri = mediaUri(info.editionId, info.cover.split('/').last);
        return AspectRatio(
          aspectRatio: ratio,
          child: Image(
            image: uri.scheme == 'asset'
                ? AssetImage(uri.path.substring(1))
                : NetworkImage(uri.toString()),
            fit: BoxFit.cover,
            errorBuilder: (_, e, st) => placeholder(),
            excludeFromSemantics: true,
          ),
        );
      }
      return AspectRatio(
        aspectRatio: ratio,
        child: info.cover.startsWith('design/news/')
            ? Image.asset(
                info.cover,
                fit: BoxFit.cover,
                excludeFromSemantics: true,
                errorBuilder: (_, e, st) => placeholder(),
              )
            : info.cover.isEmpty
            ? placeholder()
            : Image.network(
                Uri.base.resolve(info.cover).toString(),
                fit: BoxFit.cover,
                errorBuilder: (_, e, st) => placeholder(),
                excludeFromSemantics: true,
              ),
      );
    }
    if (article.importedPodcast || article.source != null) {
      return AspectRatio(
        aspectRatio: ratio,
        child: ColoredBox(
          color: context.ink.activeSubtitle,
          child: Icon(
            article.importedPodcast ? Icons.podcasts : Icons.headphones,
            size: 56,
            color: context.ink.primary,
          ),
        ),
      );
    }
    if (id < 102 || id == 106) {
      return AspectRatio(
        aspectRatio: ratio,
        child: Image.network(
          Uri.base.resolve(id == 106 ? 'sleep.png' : 'cover.png').toString(),
          fit: BoxFit.cover,
          excludeFromSemantics: true,
        ),
      );
    }
    if (id > 105 && tile == null) {
      return AspectRatio(
        aspectRatio: ratio,
        child: ColoredBox(
          color: context.ink.activeSubtitle,
          child: Icon(
            id == 106 ? Icons.bedtime_outlined : Icons.subtitles_outlined,
            size: 48,
            color: context.ink.primary,
          ),
        ),
      );
    }
    final n = tile ?? id - 102;
    return AspectRatio(
      aspectRatio: ratio,
      child: LayoutBuilder(
        builder: (context, box) {
          final w = box.maxWidth * 2.025, h = box.maxHeight * 2.025;
          return ClipRect(
            child: OverflowBox(
              alignment: Alignment(n.isEven ? -.99 : .99, n < 2 ? -.99 : .99),
              minWidth: w,
              maxWidth: w,
              minHeight: h,
              maxHeight: h,
              child: tile != null
                  ? Image.asset(
                      'design/news/topics.png',
                      fit: BoxFit.fill,
                      excludeFromSemantics: true,
                    )
                  : Image.network(
                      Uri.base.resolve('topics.png').toString(),
                      fit: BoxFit.fill,
                      excludeFromSemantics: true,
                    ),
            ),
          );
        },
      ),
    );
  }
}

class ListenButton extends ConsumerWidget {
  const ListenButton(this.hit, {super.key, this.name = '播放原音'});
  final Hit hit;
  final String name;
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (!hit.article.playable) return const SizedBox.shrink();
    final active = ref.watch(
      practiceProvider.select(
        (p) => p.queue.isNotEmpty && p.current.key == hit.clip.key,
      ),
    );
    final playing =
        ref.watch(
          playbackProvider.select((s) => s.asData?.value.playing == true),
        ) &&
        active;
    final error = ref.watch(practiceProvider.select((p) => p.error)) && active;
    return IconButton.filled(
      style: IconButton.styleFrom(
        backgroundColor: context.ink.primary,
        foregroundColor: context.ink.onPrimary,
        minimumSize: const Size.square(48),
      ),
      onPressed: () =>
          active ? ref.read(practiceProvider.notifier).toggle() : ref.play(hit),
      tooltip: error
          ? '重試'
          : playing
          ? '暫停'
          : name,
      icon: Icon(
        error
            ? Icons.refresh
            : playing
            ? Icons.pause_rounded
            : Icons.play_arrow_rounded,
        size: 26,
      ),
    );
  }
}

class QuoteText extends StatelessWidget {
  const QuoteText(
    this.value, {
    super.key,
    this.phrase = '',
    this.phraseOffset,
    this.size = 23,
  });
  final int? phraseOffset;
  final String value, phrase;
  final double size;
  @override
  Widget build(BuildContext context) {
    final begin = phrase.isEmpty
        ? -1
        : phraseOffset ?? value.toLowerCase().indexOf(phrase.toLowerCase());
    final end = begin + phrase.length;
    final style = context
        .serif(size, height: 1.35)
        .copyWith(letterSpacing: -.3);
    if (begin < 0) return Text(value, style: style);
    return Text.rich(
      TextSpan(
        children: [
          TextSpan(text: value.substring(0, begin)),
          TextSpan(
            text: value.substring(begin, end),
            style: TextStyle(
              backgroundColor: context.ink.wordHighlight,
              color: context.ink.onWordHighlight,
            ),
          ),
          TextSpan(text: value.substring(end)),
        ],
      ),
      style: style,
    );
  }
}

class Example extends StatelessWidget {
  const Example(
    this.hit, {
    super.key,
    this.phrase = '',
    this.showChinese = true,
    this.onOpen,
  });
  final Hit hit;
  final String phrase;
  final bool showChinese;
  final VoidCallback? onOpen;
  @override
  Widget build(BuildContext context) {
    final line = hit.clip.line;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              if (hit.article.playable) ...[
                ListenButton(hit),
                const SizedBox(width: 12),
              ],
              Expanded(
                child: Text(
                  '${hit.article.story.title}    /    ${hit.timestamp}',
                  style: context.meta.copyWith(
                    color: context.ink.primary,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              SaveButton(hit.clip.key, sentence: true),
            ],
          ),
          const SizedBox(height: 12),
          QuoteText(line.english, phrase: phrase),
          if (showChinese) ...[
            const SizedBox(height: 8),
            Text(
              line.chinese,
              style: context.meta.copyWith(fontSize: 16, height: 1.6),
            ),
          ],
          if (onOpen != null)
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton.icon(
                onPressed: onOpen,
                icon: const Icon(Icons.subject),
                label: const Text('回到這段上下文'),
              ),
            ),
        ],
      ),
    );
  }
}

Future<void> pushNews(
  BuildContext context,
  WidgetRef ref,
  Widget page, {
  String? routeName,
}) async {
  ref.stopNews();
  await Navigator.of(context).push(
    MaterialPageRoute<void>(
      settings: routeName == null ? null : RouteSettings(name: routeName),
      builder: (_) => page,
    ),
  );
  if (context.mounted) ref.stopNews();
}

class Desk extends StatelessWidget {
  const Desk(
    this.title,
    this.body, {
    super.key,
    this.width = 860,
    this.actions = const [],
  });
  final String title;
  final Widget body;
  final List<Widget> actions;
  final double width;
  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      leading: IconButton(
        onPressed: () => Navigator.of(context).pop(),
        icon: const Icon(Icons.arrow_back),
        tooltip: '返回',
      ),
      title: Text(title, style: const TextStyle(fontSize: 17)),
      actions: actions,
      bottom: const PreferredSize(
        preferredSize: Size.fromHeight(1),
        child: Divider(height: 1),
      ),
    ),
    body: SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(20, 32, 20, 72),
        child: Center(
          child: ConstrainedBox(
            constraints: BoxConstraints(maxWidth: width),
            child: body,
          ),
        ),
      ),
    ),
  );
}
