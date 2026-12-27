import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../providers/edition_view_model.dart';
import '../widgets/edition_widgets.dart';
import '../../providers/practice_view_model.dart';
import '../reader/article_player_route.dart';
import '../../domain/daily_lesson.dart';
import '../../domain/news_catalog.dart';
import '../../providers/news_view_model.dart';
import '../widgets/news_widgets.dart';

class DailyLessonPage extends ConsumerStatefulWidget {
  const DailyLessonPage(this.plan, {super.key});
  final List<DailyMoment> plan;

  @override
  ConsumerState<DailyLessonPage> createState() => _LessonState();
}

class _LessonState extends ConsumerState<DailyLessonPage> {
  int index = 0;
  bool listening = false;
  String? choice;
  final correct = <int>{};
  final saved = <int>{};
  DailyMoment get moment => widget.plan[index];
  Hit get current => listening ? moment.scene : moment.news!;

  @override
  void initState() {
    super.initState();
    listening = moment.news == null;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) ref.play(current);
    });
  }

  void _listen() {
    setState(() => listening = true);
    ref.play(current);
  }

  void _answer(String value) {
    if (choice != null) return;
    final right = value == moment.scene.clip.line.chinese.trim();
    setState(() {
      choice = value;
      if (right) correct.add(index);
    });
    final clip = moment.scene.clip;
    final journal = ref.read(editionProvider);
    final vm = ref.read(editionProvider.notifier);
    if (!right) {
      ref.markHard(moment.scene);
      saved.add(index);
    } else if (!journal.saved.contains(clip.key)) {
      vm.bookmark(clip.key);
      vm.rate(clip, true, reviewDay: DateTime.now());
      saved.add(index);
    }
  }

  void _next() {
    ref.stopNews();
    setState(() {
      index++;
      choice = null;
      if (index < widget.plan.length) listening = moment.news == null;
    });
    if (index < widget.plan.length) ref.play(current);
  }

  @override
  Widget build(BuildContext context) {
    final count = widget.plan.length;
    if (index == count) return Desk('今日練習', _summary(), width: 640);
    final hit = current;
    final line = hit.clip.line;
    final stage = choice != null
        ? '核對原句'
        : listening
        ? '盲聽'
        : '新聞原音';
    final practice = ref.watch(practiceProvider);
    final failed =
        practice.queue.isNotEmpty &&
        practice.current.key == hit.clip.key &&
        practice.error;
    final revealed = choice != null;
    final options = listeningChoices(moment.scene);
    final heard = practice.completed(hit.clip.key);
    return Desk(
      '今日練習',
      Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Overline('第 ${index + 1} / $count 句　　$stage'),
          const SizedBox(height: 18),
          Text(
            !listening || revealed
                ? moment.phrase
                : options.length > 1
                ? '你聽到的是哪一句？'
                : '聽聽這句話的意思',
            style: context.serif(listening ? 26 : 34, height: 1.24),
          ),
          const SizedBox(height: 18),
          Row(
            children: [
              ListenButton(hit, name: failed ? '重試' : '重聽這句'),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      failed
                          ? '片段載入失敗，點左側重試'
                          : listening
                          ? hit.article.story.title
                          : hit.article.publisher,
                      style: const TextStyle(fontWeight: FontWeight.w600),
                    ),
                    Text(
                      '${hit.timestamp}　/　${clipSeconds(hit)} 秒${hit.article.podcast ? "　·　情境對話" : ""}',
                      style: context.meta,
                    ),
                  ],
                ),
              ),
            ],
          ),
          const Divider(height: 38),
          if (listening && !revealed) ...[
            ..._choices(options, heard, failed),
          ] else ...[
            if (revealed) ...[
              Text(
                correct.contains(index) ? '答對了' : '再聽一次，留意這個說法',
                style: TextStyle(
                  color: context.ink.primary,
                  fontWeight: FontWeight.bold,
                ),
              ),
              const SizedBox(height: 10),
            ],
            QuoteText(line.english, phrase: moment.phrase),
            const SizedBox(height: 10),
            Text(
              line.chinese,
              style: context.meta.copyWith(fontSize: 17, height: 1.55),
            ),
            if (revealed && moment.meaning.isNotEmpty) ...[
              const SizedBox(height: 20),
              Text(
                moment.meaning,
                style: TextStyle(
                  color: context.ink.primary,
                  height: 1.65,
                  fontSize: 16,
                ),
              ),
            ],
            const SizedBox(height: 24),
            Wrap(
              spacing: 14,
              runSpacing: 8,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                ActionButton(
                  !listening
                      ? '換個情境聽'
                      : index + 1 == count
                      ? '看練習結果'
                      : '下一句',
                  !listening
                      ? Icons.headphones_rounded
                      : Icons.arrow_forward_rounded,
                  listening ? _next : _listen,
                ),
                TextButton(
                  onPressed: () => openArticlePlayer(
                    context,
                    ref,
                    hit.article,
                    index: hit.index,
                  ),
                  child: Text(hit.article.podcast ? '聽完整對話' : '聽完整新聞'),
                ),
              ],
            ),
          ],
        ],
      ),
      width: 640,
      key: ValueKey((index, listening, revealed)),
    );
  }

  List<Widget> _choices(List<String> options, bool heard, bool failed) => [
    Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Text(
        heard
            ? '選出最接近的意思'
            : failed
            ? '請重試，或先看原句'
            : '聽完這句再作答',
        style: context.meta,
      ),
    ),
    if (options.length > 1)
      for (final (i, text) in options.indexed)
        TextButton(
          style: TextButton.styleFrom(
            alignment: Alignment.centerLeft,
            padding: const EdgeInsets.symmetric(vertical: 16, horizontal: 4),
          ),
          onPressed: heard ? () => _answer(text) : null,
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('${String.fromCharCode(65 + i)}　', style: context.serif(19)),
              Expanded(
                child: Text(
                  text,
                  style: TextStyle(
                    fontSize: 17,
                    height: 1.55,
                    color: heard
                        ? context.ink.textPrimary
                        : context.ink.textSecondary,
                  ),
                ),
              ),
            ],
          ),
        ),
    TextButton(
      onPressed: heard || failed ? () => _answer('') : null,
      child: Text(
        failed
            ? '改讀字幕，留待複習'
            : options.length < 2
            ? '核對原句'
            : '還沒聽懂，看看原句',
      ),
    ),
  ];

  Widget _summary() => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      const Overline('今日回顧'),
      const SizedBox(height: 18),
      Text(
        '聽懂了 ${correct.length} / ${widget.plan.length} 句',
        style: context.serif(30),
      ),
      const SizedBox(height: 10),
      Text(
        [
          if (saved.difference(correct).isNotEmpty) '沒聽懂的句子已加入複習。',
          if (saved.intersection(correct).isNotEmpty) '第一次答對的句子，明天會再出現。',
          '點播放鍵再聽一次。',
        ].join(),
        style: context.meta.copyWith(fontSize: 16, height: 1.6),
      ),
      const SizedBox(height: 20),
      for (final (i, m) in widget.plan.indexed) ...[
        const Divider(height: 1),
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 14),
          child: Row(
            children: [
              ListenButton(m.scene, name: '重聽 ${m.phrase}'),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(m.phrase, style: context.serif(21)),
                    Text(
                      correct.contains(i) ? '答對' : '再練一次',
                      style: context.meta,
                    ),
                  ],
                ),
              ),
              if (m.news case final h?)
                IconButton(
                  tooltip: '回到新聞原音',
                  icon: const Icon(Icons.newspaper_outlined),
                  onPressed: () => openArticlePlayer(
                    context,
                    ref,
                    h.article,
                    index: h.index,
                  ),
                ),
            ],
          ),
        ),
      ],
      const SizedBox(height: 18),
      ActionButton('回到今日', Icons.check_rounded, () => Navigator.pop(context)),
    ],
  );
}
