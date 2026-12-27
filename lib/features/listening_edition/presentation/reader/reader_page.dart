import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../../../core/account/account_scope_providers.dart';
import '../../../dictionary/domain/original_word_context.dart';
import '../../../dictionary/widgets/dictionary_word_text.dart';
import '../../../learning/domain/learning_session.dart';
import '../../../library/domain/material_repository.dart';
import '../../../player/player_view_model.dart';
import '../../../player/services/material_playback_loader.dart';
import '../widgets/edition_widgets.dart';
import '../../providers/edition_view_model.dart';
import '../../domain/news_catalog.dart';
import '../../domain/vocabulary.dart';
import 'term_bookmark.dart';
import '../widgets/news_widgets.dart';
import '../practice/gap_page.dart';
import 'listening_guide.dart';
import '../practice/study_modes.dart';
import '../today/commuter_queue_bar.dart';
import '../../domain/daily_catalog.dart';
import '../widgets/share_card_sheet.dart';

class ReaderPage extends ConsumerStatefulWidget {
  const ReaderPage(
    this.article, {
    super.key,
    this.index,
    this.material,
    this.playbackLoader,
    this.preview = false,
    this.autoplay = false,
    this.onAdvanceQueue,
  });
  final Article article;
  final int? index;
  final LearningMaterial? material;
  final MaterialPlaybackLoader? playbackLoader;
  final bool preview;
  final bool autoplay;
  final void Function(BuildContext, WidgetRef, DailyEntry)? onAdvanceQueue;
  @override
  ConsumerState<ReaderPage> createState() => _ReaderState();
}

class _ReaderState extends ConsumerState<ReaderPage> {
  Article get a => widget.article;
  late final keys = List.generate(a.story.lines.length, (_) => GlobalKey());
  late int active;
  int language = 0;
  bool continuous = true;
  double? dragging;
  final dictionary = DictionaryLookupCoordinator();
  bool get whole => widget.material != null;
  PlayerViewModel get player => ref.read(playerViewModelProvider.notifier);
  bool _owns(PlayerViewState state) =>
      whole &&
      state.material?.id == widget.material!.id &&
      state.material?.ownerId == widget.material!.ownerId;
  int _offset(PlayerViewState state) => state.englishTrack?.offsetMs ?? 0;

  int _lineFor(int subtitleMs) {
    var lower = 0;
    var upper = a.starts.length;
    while (lower < upper) {
      final middle = (lower + upper) ~/ 2;
      if (a.starts[middle] <= subtitleMs) {
        lower = middle + 1;
      } else {
        upper = middle;
      }
    }
    return (lower - 1).clamp(0, a.starts.length - 1);
  }

  Future<void> _open({bool jump = false}) async {
    final item = widget.material;
    if (item == null) return;
    await player.open(
      item,
      initialCueId: jump ? a.source?.cues[active] : null,
      initialSubtitleMs: (widget.preview || jump && a.source == null)
          ? a.starts[active]
          : null,
      playbackLoader: widget.playbackLoader,
      autoplay: jump || widget.autoplay,
    );
    if (mounted && _owns(ref.read(playerViewModelProvider))) {
      await player.setCuePlaybackMode(
        continuous ? CuePlaybackMode.continuous : CuePlaybackMode.pauseAfterCue,
      );
    }
  }

  final scroll = ScrollController();
  @override
  void initState() {
    super.initState();
    active = widget.index ?? ref.read(editionProvider).start(a.story);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (active > 0) _follow(active);
      if (whole) {
        unawaited(_open(jump: widget.index != null));
      }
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

  void _select(int i) {
    if (i == active) return;
    setState(() => active = i);
    if (widget.preview) {
      ref.read(editionProvider.notifier).checkpoint(a.story.clip(i));
    }
    if (!dictionary.isOpen) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && active == i) _follow(i);
      });
    }
  }

  Future<void> _play(int i) async {
    dictionary.close();
    _select(i);
    if (whole) {
      final state = ref.read(playerViewModelProvider);
      if (!_owns(state) || !state.isReady) {
        await _open(jump: true);
        return;
      }
      final cueId =
          a.source?.cues[i] ??
          state.englishTrack?.cues
              .where((cue) => cue.startMs == a.starts[i])
              .firstOrNull
              ?.id;
      if (cueId != null) {
        await player.playCue(cueId);
      } else {
        await player.seekTo((a.starts[i] + _offset(state)).clamp(0, 1 << 31));
        if (mounted &&
            ref.read(playerViewModelProvider).playback?.playing != true) {
          await player.togglePlayback();
        }
      }
    } else {
      ref.read(editionProvider.notifier).checkpoint(a.story.clip(i));
    }
  }

  void _changeMode() {
    setState(() => continuous = !continuous);
    if (whole) {
      unawaited(
        player.setCuePlaybackMode(
          continuous
              ? CuePlaybackMode.continuous
              : CuePlaybackMode.pauseAfterCue,
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    ref.listen(accountScopeProvider, (old, next) {
      if (old?.ownerId != next.ownerId || old?.cloudUid != next.cloudUid) {
        Navigator.maybePop(context);
      }
    });
    if (whole) {
      ref.listen(playerViewModelProvider, (_, next) {
        final position = next.playback?.positionMs;
        if (_owns(next) && position != null && dragging == null) {
          _select(_lineFor(position - _offset(next)));
        }
      });
    }
    final compact = MediaQuery.sizeOf(context).width < 690 || context.largeType;
    Future<void> gap() async {
      if (whole &&
          ref.read(playerViewModelProvider).playback?.playing == true) {
        await player.togglePlayback();
      }
      if (!mounted || !context.mounted) return;
      await pushNews(context, ref, GapPage(a, active));
      if (mounted && whole && !_owns(ref.read(playerViewModelProvider))) {
        await _open();
      }
    }

    void video() => launchUrl(
      Uri.https('www.youtube.com', '/watch', {
        'v': a.video,
        't': '${a.starts[active] ~/ 1000}s',
      }),
    );
    void share() => showShareCardSheet(
      context,
      title: a.story.title,
      subtitle: [
        if (a.publisher.isNotEmpty) a.publisher,
        a.duration,
      ].join(' · '),
      highlights: [
        for (final n in a.notes.take(3))
          n.meaning.isEmpty ? n.term : '${n.term} — ${n.meaning}',
      ],
      shareUrl: buildArticleShareUri(a, challenge: a.feature != null),
      isPublicOriginal: a.podcast && (a.issue?.analysis?.isSynthetic ?? false),
    );
    return Scaffold(
      appBar: AppBar(
        titleSpacing: compact ? 2 : null,
        leading: IconButton(
          tooltip: '返回',
          onPressed: () => Navigator.pop(context),
          icon: const Icon(Icons.arrow_back),
        ),
        title: Text(
          a.story.title,
          style: context.serif(compact ? 17 : 22, height: 1.2),
          maxLines: compact && !context.largeType ? 2 : 1,
          overflow: TextOverflow.ellipsis,
        ),
        actions: [
          if (a.moments.isNotEmpty || a.notes.isNotEmpty)
            GuideButton(
              a,
              inReader: true,
              onOpen: (hit) {
                final i = hit.index;
                if (i == active) _follow(i);
                unawaited(_play(i));
              },
            ),
          if (compact)
            PopupMenuButton<String>(
              tooltip: '更多播放工具',
              onSelected: (key) {
                if (key == 'gap') gap();
                if (key == 'video') video();
                if (key == 'share') share();
              },
              itemBuilder: (_) => [
                const PopupMenuItem(value: 'gap', child: Text('原句填空')),
                if (a.video.isNotEmpty)
                  const PopupMenuItem(
                    value: 'video',
                    child: Text('在 YouTube 開啟原片'),
                  ),
                const PopupMenuItem(value: 'share', child: Text('分享挑戰與學習卡')),
              ],
            )
          else ...[
            TextButton(onPressed: gap, child: const Text('原句填空')),
            if (a.video.isNotEmpty)
              IconButton(
                tooltip: '在 YouTube 開啟原片',
                icon: const Icon(Icons.open_in_new),
                onPressed: video,
              ),
            IconButton(
              tooltip: '分享挑戰與學習卡',
              icon: const Icon(Icons.share_outlined),
              onPressed: share,
            ),
          ],
          SaveButton(a.story.key),
        ],
      ),
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 900),
            child: Column(
              children: [
                CommuterQueueBar(
                  article: a,
                  onAdvance: widget.onAdvanceQueue == null
                      ? null
                      : (next) => widget.onAdvanceQueue!(context, ref, next),
                ),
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
                            whole ? '盲聽' : '中文',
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
                      if (whole)
                        TextButton.icon(
                          onPressed: _changeMode,
                          icon: Icon(
                            continuous
                                ? Icons.playlist_play
                                : Icons.repeat_one_outlined,
                          ),
                          label: Text(continuous ? '連續播放' : '逐句播放'),
                        )
                      else
                        Text(
                          a.playable ? '此預覽只有練習片段' : '純字幕',
                          style: context.meta,
                        ),
                    ],
                  ),
                ),
                const Divider(height: 1),
                Expanded(
                  child: SingleChildScrollView(
                    controller: scroll,
                    child: Column(
                      children: [
                        if (a.issue != null && !a.podcast)
                          Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 14),
                            child: Align(
                              alignment: Alignment.centerLeft,
                              child: StudyModeStrip(a),
                            ),
                          ),
                        for (int i = 0; i < keys.length; i++) _cue(i, compact),
                      ],
                    ),
                  ),
                ),
                const Divider(height: 1),
                Consumer(builder: (_, controls, _) => _controls(controls)),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _controls(WidgetRef controls) {
    final full = whole
        ? controls.watch(playerViewModelProvider)
        : const PlayerViewState();
    final snapshot = _owns(full) ? full.playback : null;
    final total = snapshot?.durationMs ?? a.ends.last;
    final playing = snapshot?.playing == true;
    final position = snapshot?.positionMs ?? a.starts[active];
    final error = _owns(full) ? full.errorMessage : null;
    final looping = full.learning?.playbackMode == CuePlaybackMode.repeatCue;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (whole && total > 0)
          Row(
            children: [
              const SizedBox(width: 12),
              Text(
                clock((dragging?.round() ?? position).clamp(0, total)),
                style: context.meta,
              ),
              Expanded(
                child: Slider(
                  key: const ValueKey('newsPlaybackPosition'),
                  value: (dragging ?? position.toDouble()).clamp(
                    0,
                    total.toDouble(),
                  ),
                  max: total.toDouble(),
                  semanticFormatterCallback: (value) => clock(value.round()),
                  onChanged: !full.isReady
                      ? null
                      : (value) => setState(() => dragging = value),
                  onChangeEnd: (value) {
                    setState(() => dragging = null);
                    _seek(value.round().clamp(0, total - 1), full);
                  },
                ),
              ),
              Text(clock(total), style: context.meta),
              const SizedBox(width: 12),
            ],
          ),
        if (error != null) Text(error, style: context.meta),
        Padding(
          padding: const EdgeInsets.only(bottom: 8),
          child: Wrap(
            alignment: WrapAlignment.center,
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: 6,
            children: [
              if (whole)
                TextButton(
                  onPressed: () =>
                      player.setSpeed(_nextSpeed(snapshot?.speed ?? 1)),
                  child: Text('${snapshot?.speed ?? 1}×'),
                ),
              IconButton(
                tooltip: '上一句',
                onPressed: active == 0 ? null : () => _play(active - 1),
                icon: const Icon(Icons.skip_previous_rounded),
              ),
              if (whole)
                IconButton.filled(
                  style: IconButton.styleFrom(
                    backgroundColor: context.ink.primary,
                    foregroundColor: context.ink.onPrimary,
                  ),
                  tooltip: error != null
                      ? '重試播放'
                      : playing
                      ? '暫停'
                      : '播放',
                  onPressed: whole && full.isLoading
                      ? null
                      : () => _toggle(full),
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
              if (whole)
                IconButton(
                  tooltip: looping ? '結束循環' : '單句循環',
                  onPressed: () => player.setCuePlaybackMode(
                    looping
                        ? (continuous
                              ? CuePlaybackMode.continuous
                              : CuePlaybackMode.pauseAfterCue)
                        : CuePlaybackMode.repeatCue,
                  ),
                  icon: Icon(looping ? Icons.repeat_one_on : Icons.repeat_one),
                ),
              TextButton(
                onPressed: () => _follow(active),
                child: Text('${active + 1} / ${keys.length}'),
              ),
            ],
          ),
        ),
      ],
    );
  }

  double _nextSpeed(double value) => switch (value) {
    1 => .8,
    .8 => .65,
    .65 => 1.2,
    _ => 1,
  };

  Future<void> _toggle(PlayerViewState full) async {
    if (_owns(full) && full.isReady) {
      await player.togglePlayback();
    } else {
      await _play(active);
    }
  }

  void _seek(int position, PlayerViewState full) {
    dictionary.close();
    _select(_lineFor(position - _offset(full)));
    unawaited(player.seekTo(position));
  }

  Widget _cue(int i, bool small) {
    final line = a.story.lines[i];
    final focused = active == i;
    final hidden = language == 2 && whole;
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
                        DictionaryWordText(
                          text: line.english,
                          style: context
                              .serif(small ? 20 : 23, height: 1.35)
                              .copyWith(letterSpacing: -.3),
                          coordinator: dictionary,
                          contextNotes: {
                            for (final note in a.notes.where(
                              (n) => n.index == i,
                            ))
                              note.term: note.meaning,
                          },
                          highlightPhrase: focused ? line.phrase : '',
                          phraseStyle: TextStyle(
                            backgroundColor: context.ink.wordHighlight,
                            color: context.ink.onWordHighlight,
                          ),
                          originalContext:
                              widget.preview || widget.material == null
                              ? null
                              : OriginalWordContext(
                                  materialId: widget.material!.id,
                                  materialTitle: a.story.title,
                                  startMs: a.starts[i],
                                  endMs: a.ends[i],
                                  english: line.english,
                                  translations: [
                                    if (line.chinese.isNotEmpty) line.chinese,
                                  ],
                                ),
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
                      if (focused && language == 0) ...[
                        for (final note in a.notes.where((n) => n.index == i))
                          Padding(
                            padding: const EdgeInsets.only(top: 10),
                            child: Row(
                              children: [
                                Expanded(
                                  child: Text(
                                    note.meaning.contains(note.term)
                                        ? note.meaning
                                        : '${note.term}　${note.meaning}',
                                    style: TextStyle(
                                      color: context.ink.primary,
                                      height: 1.6,
                                    ),
                                  ),
                                ),
                                TermBookmark(WordUse(a, note)),
                              ],
                            ),
                          ),
                        if (a.notes.isEmpty && line.note.isNotEmpty)
                          Text(line.note, style: context.meta),
                      ],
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
