// Isolated visual QA entrypoint. No production Firebase or media writes.
import 'dart:convert';
import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:english_learning_player/core/design_system/editorial_theme.dart';
import 'package:english_learning_player/core/account/account_scope.dart';
import 'package:english_learning_player/core/account/account_scope_providers.dart';
import 'package:english_learning_player/core/audio/audio_engine.dart';
import 'package:english_learning_player/core/audio/audio_engine_provider.dart';
import 'package:english_learning_player/core/audio/audio_media_session_provider.dart';
import 'package:english_learning_player/core/audio/speech_playback.dart';
import 'package:english_learning_player/features/bookmarks/bookmark_dependencies.dart';
import 'package:english_learning_player/features/progress/progress_dependencies.dart';
import 'package:english_learning_player/features/progress/domain/progress_models.dart';
import 'package:english_learning_player/features/library/domain/material_repository.dart';
import 'package:english_learning_player/features/library/library_dependencies.dart';
import 'package:english_learning_player/features/subtitles/domain/subtitle_models.dart';
import 'package:english_learning_player/features/subtitles/domain/subtitle_timeline.dart';
import 'package:english_learning_player/features/player/player_dependencies.dart';
import 'package:english_learning_player/features/player/player_page.dart';
import 'package:english_learning_player/features/player/widgets/playback_controls.dart';
import 'package:english_learning_player/features/player/widgets/subtitle_cue_card.dart';
import 'package:english_learning_player/features/player/services/material_playback_loader.dart';
import 'package:english_learning_player/features/dictionary/dictionary_dependencies.dart';
import 'package:english_learning_player/features/dictionary/data/dictionary_repository.dart';
import 'package:english_learning_player/features/dictionary/domain/word.dart';
import 'package:english_learning_player/features/learning_content/domain/learning_document.dart';
import 'package:english_learning_player/features/learning_content/domain/learning_source.dart';
import 'package:english_learning_player/features/learning_content/domain/learning_playback_index.dart';
import 'package:english_learning_player/features/learning_content/domain/learning_notes.dart';
import 'package:english_learning_player/features/learning_content/domain/personal_learning.dart';
import 'package:english_learning_player/features/learning_content/personal_learning_view_model.dart';
import 'package:english_learning_player/features/learning_content/domain/learning_content_repository.dart';
import 'package:english_learning_player/features/learning_content/learning_playback_dependencies.dart';
import 'package:english_learning_player/features/learning_content/learning_notes_view_model.dart';

import '../test/fakes/fake_audio_engine.dart';
import '../test/fakes/fake_audio_media_session.dart';
import '../test/fakes/fake_bookmark_repository.dart';
import '../test/fakes/fake_progress_repository.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final material = LearningMaterial(
    id: 'material-1',
    ownerId: 'owner-1',
    title: 'Mobile reading — visual QA',
    audioAssetId: 'asset-1',
    status: MaterialStatus.localReady,
    createdAt: DateTime.utc(2026),
    durationMs: 620000,
  );
  final uri = Uri.parse('https://fixture.invalid/synthetic.m4a');
  final english = [
    'Lauren was worried about getting to the hospital.',
    "Lauren didn't have any transport and has a toddler to look after,",
    'so she asked for help.',
    'The family needed another solution.',
    'The local team was reviewing the options.',
  ];
  final chinese = [
    'Lauren 擔心如何前往醫院。',
    'Lauren 沒有交通工具，還有一名幼兒要照顧，',
    '因此她尋求協助。',
    '這個家庭需要另一個解決方案。',
    '當地團隊正在評估可行方案。',
  ];
  final starts = [57000, 61000, 64000, 67000, 71000],
      ends = [61000, 64000, 67000, 71000, 75000];
  final tracks = [
    for (final (lang, text) in [('en', english), ('zh-TW', chinese)])
      SubtitleTrack(
        id: lang,
        ownerId: material.ownerId,
        materialId: material.id,
        languageTag: lang,
        sourceName: 'fixture.srt',
        originalBytes: utf8.encode(text.join('\n')),
        revision: 1,
        offsetMs: 0,
        selectionMode: SubtitleSelectionMode.manual,
        isSelected: true,
        cues: [
          for (var i = 0; i < text.length; i++)
            SubtitleCue(
              id: '$lang-$i',
              sequence: i + 1,
              startMs: starts[i],
              endMs: ends[i],
              text: text[i],
            ),
        ],
      ),
  ];
  final source = LearningSource.fromTracks(tracks[0], chinese: tracks[1]);
  final payload = jsonDecode(_template) as LearningJson;
  final sentence = source.sentences.firstWhere(
    (s) => s.text.contains('toddler'),
  );
  final items = (payload['items'] as List).cast<LearningJson>();
  final samples = [
    (
      'look-after',
      'look after',
      'look after',
      '照顧',
      {
        'usage': '照顧某人。',
        'alternatives': ['take care of'],
      },
    ),
    (
      'toddler',
      'toddler',
      'toddler',
      '幼兒',
      {
        'lemma': 'toddler',
        'partOfSpeech': 'noun',
        'sense': 'young child',
        'collocations': <String>[],
        'wordFamily': <String>[],
      },
    ),
    (
      'past-negative',
      'did not + verb',
      "didn't have",
      '過去式否定',
      {
        'rule': 'did not + 原形動詞',
        'structure': '主詞 + did not + 原形動詞',
        'rewrite': 'Lauren had no transport.',
        'commonMistakes': <Object>[],
      },
    ),
    (
      'sentence-analysis',
      '句型解析',
      sentence.text,
      '句型拆解',
      {
        'mainClause': sentence.text,
        'steps': [
          {
            'text': 'has a toddler to look after',
            'explanationZhTw': '不定詞修飾名詞。',
          },
        ],
      },
    ),
  ];
  for (final (i, sample) in samples.indexed) {
    final item = items[i];
    final start = sentence.text.indexOf(sample.$3);
    item.addAll({
      'key': sample.$1,
      'displayText': sample.$2,
      'meaningZhTw': sample.$4,
      'details': sample.$5,
      'occurrences': [
        {
          'sentenceId': sentence.id,
          'start': start,
          'end': start + sample.$3.length,
          'matchedText': sample.$3,
        },
      ],
    });
    item['itemId'] = learningItemId(item);
  }
  // Opt-in richer fixture for the three-level learning UI. Keep the
  // existing contextual-learning fixture unchanged by default.
  final layers = Uri.base.queryParameters['layers'] == '1';
  if (layers) {
    items[0]['generatedExamples'] = [
      {'english': 'Who will look after the children?', 'zhTw': '誰會照顧孩子？'},
    ];
    items[1]['explanationZhTw'] = '指剛學會走路或正在學習走路的幼兒。本文用來說明 Lauren 的照顧責任。';
    (items[1]['details'] as LearningJson).addAll({
      'ipa': '/ˈtɒd.lər/',
      'collocations': ['look after a toddler', 'young toddler'],
      'wordFamily': ['toddle'],
    });
    items[1]['generatedExamples'] = [
      {'english': 'The toddler is learning to walk.', 'zhTw': '這名幼兒正在學習走路。'},
      {
        'english': 'She reads to her toddler every night.',
        'zhTw': '她每天晚上讀書給幼兒聽。',
      },
    ];
    items[2]['generatedExamples'] = [
      {'english': 'I did not have enough time.', 'zhTw': '我沒有足夠的時間。'},
    ];
    (items[2]['details'] as LearningJson)['commonMistakes'] = [
      {
        'english': 'I did not had enough time.',
        'zhTw': 'did not 後接原形動詞 have，不用 had。',
      },
    ];
    (items[3]['details'] as LearningJson).addAll({
      'mainClause': 'Lauren did not have transport, so she asked for help.',
      'steps': [
        {
          'text': "Lauren didn't have any transport",
          'explanationZhTw': '主要背景：Lauren 沒有交通工具。',
        },
        {
          'text': 'and has a toddler to look after',
          'explanationZhTw': 'and 並列另一項照顧責任；to look after 修飾 toddler。',
        },
        {'text': 'so she asked for help.', 'explanationZhTw': 'so 引出結果：她尋求協助。'},
      ],
    });
    for (final (word, ipa, meaning, definition, example, translation) in [
      (
        'transport',
        '/ˈtræn.spɔːt/',
        '交通工具；運輸',
        'a way of travelling',
        'Public transport is limited.',
        '大眾運輸較為有限。',
      ),
      (
        'hospital',
        '/ˈhɒs.pɪ.təl/',
        '醫院',
        'a place that provides medical care',
        'She works at a hospital.',
        '她在醫院工作。',
      ),
      (
        'solution',
        '/səˈluː.ʃən/',
        '解決方案',
        'a way to solve a problem',
        'We found a solution.',
        '我們找到了解決方案。',
      ),
      (
        'options',
        '/ˈɒp.ʃənz/',
        '選項',
        'things that can be chosen',
        'Consider all your options.',
        '考慮所有選項。',
      ),
    ]) {
      final sourceSentence = source.sentences.firstWhere(
        (s) => s.text.contains(word),
      );
      final start = sourceSentence.text.indexOf(word);
      final item = <String, Object?>{
        'kind': 'vocabulary',
        'subtype': 'word',
        'key': 'fixture-$word',
        'displayText': word,
        'cefrEstimate': 'B2',
        'meaningZhTw': meaning,
        'explanationZhTw': meaning,
        'occurrences': [
          {
            'sentenceId': sourceSentence.id,
            'start': start,
            'end': start + word.length,
            'matchedText': word,
          },
        ],
        'generatedExamples': [
          {'english': example, 'zhTw': translation},
        ],
        'details': {
          'lemma': word,
          'partOfSpeech': 'noun',
          'sense': definition,
          'ipa': ipa,
          'collocations': <String>[],
          'wordFamily': <String>[],
        },
      };
      item['itemId'] = learningItemId(item);
      items.add(item);
    }
  }
  payload['source'] = source.toJson();
  payload['sentences'] = source.sentences.map((s) => s.toJson()).toList();
  final validated = const LearningContentValidator().validate(
    utf8.encode(jsonEncode(payload)),
    source,
  );
  final snapshot = LearningContentSnapshot(
    revision: LearningRevision(
      materialId: material.id,
      documentId: 'fixture',
      generationKey: validated.generationKey,
      importedAtMs: 0,
      isSelected: true,
    ),
    availability: LearningAvailability.current,
    payload: validated.json,
    validated: validated,
    englishTrackId: tracks[0].id,
    englishTrackRevision: 1,
    englishOffsetMs: 0,
    timeline: layers ? SubtitleTimeline(tracks[0], tracks[1]) : null,
  );
  final index = LearningPlaybackIndex.build(snapshot, tracks[0], tracks[1])!;
  final notes = projectLearningNotes(
    snapshot: snapshot,
    materialTitle: material.title,
    history: const [],
    pendingCount: 0,
  );
  final audio = FakeAudioEngine({uri: 620000});
  final progress = FakeProgressRepository();
  progress.localPositions[material.id] = LocalPlaybackPosition(
    materialId: material.id,
    positionMs: 62000,
    lastPlayedAtMs: 1,
  );
  runApp(
    ProviderScope(
      overrides: [
        accountScopeProvider.overrideWithValue(AccountScope(material.ownerId)),
        audioEngineProvider.overrideWithValue(audio),
        audioMediaSessionProvider.overrideWith(
          (ref) async => FakeAudioMediaSession(),
        ),
        progressRepositoryProvider.overrideWith((ref) async => progress),
        bookmarkRepositoryProvider.overrideWith(
          (ref) async => FakeBookmarkRepository(),
        ),
        materialRepositoryProvider.overrideWith(
          (ref) async => _FakeMaterialRepository(material, tracks),
        ),
        materialPlaybackLoaderProvider.overrideWith((ref) async {
          final bundle = MaterialPlaybackBundle(
            material: material,
            source: MediaSource(materialId: material.id, uri: uri),
            subtitleTracks: tracks,
          );
          final scenario = Uri.base.queryParameters['progressive'];
          return scenario == null
              ? _FixedLoader(bundle)
              : _ProgressiveFixtureLoader(bundle, scenario);
        }),
        savedDictionaryWordsProvider.overrideWith((ref) async => []),
        dictionaryRepositoryProvider.overrideWith(
          (ref) async => _FixtureDictionaryRepository(),
        ),
        speechPlaybackProvider.overrideWithValue(
          SpeechPlayback(audio, _FixtureSpeech()),
        ),
        learningPlaybackIndexProvider.overrideWith((ref, key) async => index),
        learningNotesProvider.overrideWith((ref, key) async => notes),
        personalLearningProvider.overrideWith(
          (ref, key) async => const PersonalLearningSnapshot(),
        ),
      ],
      child: _Measure(
        audio: audio,
        child: MaterialApp(
          theme: EditorialTheme.light,
          darkTheme: EditorialTheme.dark,
          themeMode: Uri.base.queryParameters['theme'] == 'dark'
              ? ThemeMode.dark
              : ThemeMode.light,
          builder: (context, child) {
            final scale =
                double.tryParse(Uri.base.queryParameters['scale'] ?? '1') ?? 1;
            return MediaQuery(
              data: MediaQuery.of(context)
                  .copyWith(textScaler: TextScaler.linear(scale)),
              child: child!,
            );
          },
          home: PlayerPage(material: material),
        ),
      ),
    ),
  );
}

class _Measure extends StatefulWidget {
  const _Measure({required this.child, required this.audio});
  final FakeAudioEngine audio;
  final Widget child;
  @override
  State<_Measure> createState() => _MeasureState();
}

class _MeasureState extends State<_Measure> {
  Timer? timer;
  @override
  void initState() {
    super.initState();
    final progressive = Uri.base.queryParameters.containsKey('progressive');
    timer = Timer.periodic(Duration(milliseconds: progressive ? 250 : 1000), (
      _,
    ) {
      if (!mounted) return;
      final sizes = <String, Object>{};
      void visit(Element e, {bool activeCue = false}) {
        final layers = Uri.base.queryParameters['layers'] == '1';
        if (layers && e.widget is Offstage && (e.widget as Offstage).offstage) {
          return;
        }
        String? key;
        if (layers) {
          final value = e.widget.key;
          if (value is ValueKey<String>) {
            if (value.value == 'workspace-tab-1') key = 'wordsTab';
            if (value.value == 'workspace-tab-2') key = 'grammarTab';
            if (value.value.startsWith('preview-original-')) key = 'original';
            if (value.value.startsWith('preview-example-')) key = 'example';
            if (value.value.startsWith('deep-study-button-')) {
              key = 'deepButton';
            }
          }
          final w = e.widget;
          if (w is Text) {
            key = switch (w.data) {
              'toddler' => 'word',
              'transport' => 'secondWord',
              'did not + verb' => 'grammarNote',
              '句型解析' => 'sentenceNote',
              '片語 (1)' => 'expressionCategory',
              '長難句 (1)' => 'sentenceCategory',
              '返回教材列表' => 'backToList',
              _ => key,
            };
          }
        }
        if (e.widget.key == const ValueKey('contextualLearningSheet')) {
          key = 'sheet';
        }
        if (e.widget.key == const ValueKey('primaryPlayPauseButton')) {
          key = 'primaryPlay';
        }
        if (e.widget.key == const ValueKey('subtitleFollowControl')) {
          key = 'followControl';
          if (e.widget is IconButton) {
            sizes['followTooltip'] = (e.widget as IconButton).tooltip ?? '';
          }
        }
        if (e.widget.key is ValueKey<String> &&
            (e.widget.key as ValueKey<String>).value.startsWith(
              'workspace-tab-',
            )) {
          key = (e.widget.key as ValueKey<String>).value;
        }
        if (e.widget is IconButton &&
            (e.widget as IconButton).tooltip == '字幕設定') {
          key = 'subtitleSettings';
        }
        if (e.widget is Tooltip) {
          final message = (e.widget as Tooltip).message;
          if (activeCue && message == '本句學習重點') key = 'badge';
        }
        if (e.widget is IconButton) {
          final tooltip = (e.widget as IconButton).tooltip;
          if (tooltip == '關閉即時學習') key = 'closeSheet';
          if (tooltip == '展開即時學習' || tooltip == '收合即時學習') key = 'resizeSheet';
        }
        if (e.widget is ListTile) {
          final title = (e.widget as ListTile).title;
          if (title is Text && title.data?.startsWith('文法：') == true) {
            key = 'grammarChoice';
          }
        }
        if (e.widget is OutlinedButton) {
          final title = (e.widget as OutlinedButton).child;
          if (title is Text && title.data == '查看完整解析') key = 'openFull';
        }
        if (e.widget is PlaybackControls) {
          key = 'player';
          if (progressive) {
            final state = (e.widget as PlaybackControls).state;
            sizes['status'] = state.status.name;
            sizes['subtitlePhase'] = state.subtitlePhase.name;
            sizes['learningSyncing'] = state.learningSyncing;
            sizes['timings'] = state.openTimingsMs;
            sizes['hasSubtitles'] = state.timeline != null;
          }
        }
        if (progressive &&
            e.widget.key == const ValueKey('subtitlePreparationPanel')) {
          key = 'subtitlePanel';
        }
        if (e.widget.key == const ValueKey('subtitleTranscriptList')) {
          key = 'transcript';
        }
        if (e.widget is SubtitleCueCard &&
            (e.widget as SubtitleCueCard).active) {
          key = 'activeCue';
          activeCue = true;
        }
        if (key != null) {
          final box = e.findRenderObject();
          if (box is RenderBox && box.hasSize) {
            final p = box.localToGlobal(Offset.zero);
            sizes[key] = {
              'x': p.dx,
              'y': p.dy,
              'width': box.size.width,
              'height': box.size.height,
            };
          }
        }
        e.visitChildren((child) => visit(child, activeCue: activeCue));
      }

      (context as Element).visitChildren(visit);
      if (sizes.containsKey('player') &&
          (sizes.containsKey('activeCue') ||
              Uri.base.queryParameters['layers'] == '1' ||
              progressive)) {
        sizes['playing'] = widget.audio.snapshot.playing;
        sizes['positionMs'] = widget.audio.snapshot.positionMs;
        debugPrint('ELP_QA ${jsonEncode(sizes)}');
      }
    });
  }

  @override
  void dispose() {
    timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

const _template = r'''{
  "schemaVersion": 1,
  "source": {
    "sourceLanguage": "en",
    "targetLanguage": "zh-TW",
    "englishContentHash": "71c3e4790532b4e1ac9f55b5cddb1d9043b9464aeef2a2149bfade1a16a610f2",
    "englishAnchorHash": "1e4947fd92fec58438fab1ad88bbdf01e7de5ba8678639f53c5d1c9445cd576a",
    "chineseAnchorHash": "5187a10f3ce916385dcc3de9e8f0a3969f58e193085b87b76f5d9b0dd4d3fc94",
    "originalBytesHash": "1d40da4a40cd9fafc02106594042704f9ee31a215732eaa9b311f45ae1f231cd"
  },
  "generation": {
    "engineVersion": "1",
    "promptVersion": "1",
    "analysisProfile": "synthetic",
    "generatedAt": "2026-12-01T00:00:00Z"
  },
  "summary": {
    "estimatedLevel": "B2",
    "topics": [
      "synthetic"
    ]
  },
  "sentences": [
    {
      "sentenceId": "s0",
      "text": "Dr. Lee will come under fire today.",
      "uncertain": false,
      "sourceSpans": [
        {
          "cueOrdinal": 0,
          "cueTextHash": "1d391d9aff934c9f55383f208a6dbf7618b6296221d7c76f6204d519175af9f9",
          "rawStartMs": 1000,
          "rawEndMs": 3000,
          "start": 0,
          "end": 17
        },
        {
          "cueOrdinal": 1,
          "cueTextHash": "57a42375194382dabf01e7e78aac98143260d63263d60e984e5e3dee8da29c8b",
          "rawStartMs": 3000,
          "rawEndMs": 6000,
          "start": 0,
          "end": 17
        }
      ]
    },
    {
      "sentenceId": "s1",
      "text": "We agree.",
      "uncertain": false,
      "sourceSpans": [
        {
          "cueOrdinal": 1,
          "cueTextHash": "57a42375194382dabf01e7e78aac98143260d63263d60e984e5e3dee8da29c8b",
          "rawStartMs": 3000,
          "rawEndMs": 6000,
          "start": 18,
          "end": 27
        }
      ]
    }
  ],
  "items": [
    {
      "itemId": "0fe32a5a519395a01b206dc1b07fb08319af63bb30f2f950084e5381c814adcd",
      "kind": "expression",
      "subtype": "idiom",
      "key": "come-under-fire",
      "displayText": "come under fire",
      "cefrEstimate": "B2",
      "meaningZhTw": "受到批評",
      "explanationZhTw": "合成教材範例。",
      "occurrences": [
        {
          "sentenceId": "s0",
          "start": 13,
          "end": 28,
          "matchedText": "come under fire"
        }
      ],
      "generatedExamples": [],
      "details": {
        "usage": "受到批評。",
        "alternatives": [
          "face criticism"
        ]
      }
    },
    {
      "itemId": "ec08a688dc57999d97bb0b25389eb98f8baf18452634a4eb6c2fde362e447558",
      "kind": "vocabulary",
      "subtype": "word",
      "key": "fire-criticism",
      "displayText": "fire",
      "cefrEstimate": "B2",
      "meaningZhTw": "批評",
      "explanationZhTw": "合成教材範例。",
      "occurrences": [
        {
          "sentenceId": "s0",
          "start": 24,
          "end": 28,
          "matchedText": "fire"
        }
      ],
      "generatedExamples": [],
      "details": {
        "lemma": "fire",
        "partOfSpeech": "noun",
        "sense": "criticism",
        "collocations": [],
        "wordFamily": []
      }
    },
    {
      "itemId": "261a6879fb32a51688e3d0d16637e5285e1664c02bef44b83a438ebe2fe58f2f",
      "kind": "grammar",
      "subtype": "tense",
      "key": "will-future",
      "displayText": "will + verb",
      "cefrEstimate": "B2",
      "meaningZhTw": "未來式",
      "explanationZhTw": "合成教材範例。",
      "occurrences": [
        {
          "sentenceId": "s0",
          "start": 8,
          "end": 17,
          "matchedText": "will come"
        }
      ],
      "generatedExamples": [],
      "details": {
        "rule": "will + 原形動詞",
        "structure": "主詞 + will + 動詞",
        "rewrite": "Dr. Lee is going to come under fire today.",
        "commonMistakes": []
      }
    },
    {
      "itemId": "e8a581eb860da839e174e412af75d8c718106847198cf9ffbf524bc0ea30f8e0",
      "kind": "sentenceAnalysis",
      "subtype": "complexSentence",
      "key": "synthetic-sentence",
      "displayText": "句型解析",
      "cefrEstimate": "B2",
      "meaningZhTw": "句型拆解",
      "explanationZhTw": "合成教材範例。",
      "occurrences": [
        {
          "sentenceId": "s0",
          "start": 0,
          "end": 35,
          "matchedText": "Dr. Lee will come under fire today."
        }
      ],
      "generatedExamples": [],
      "details": {
        "mainClause": "Dr. Lee will come under fire today.",
        "steps": [
          {
            "text": "will come",
            "explanationZhTw": "未來式。"
          }
        ]
      }
    }
  ]
}
''';

// Test-only delayed resources. No production credentials or network.
final class _ProgressiveFixtureLoader implements ProgressivePlaybackLoader {
  _ProgressiveFixtureLoader(this.bundle, this.scenario)
    : tracks = scenario == 'cached' || scenario == 'audioError'
          ? bundle.subtitleTracks
          : [];
  final MaterialPlaybackBundle bundle;
  final String scenario;
  List<SubtitleTrack> tracks;
  @override
  Future<MaterialPlaybackBundle> load(LearningMaterial material) async =>
      bundle;
  @override
  Future<List<SubtitleTrack>> readSubtitles(LearningMaterial material) async =>
      tracks;
  @override
  Future<MediaSource> openAudio(LearningMaterial material) async {
    await Future<void>.delayed(
      Duration(milliseconds: scenario == 'audioFirst' ? 1600 : 4900),
    );
    if (scenario == 'audioError') throw StateError('fixture audio unavailable');
    return bundle.source;
  }

  @override
  Future<void> refreshSubtitles(
    LearningMaterial material, {
    required void Function() onDownload,
  }) async {
    if (tracks.isEmpty) onDownload();
    await Future<void>.delayed(
      Duration(milliseconds: scenario == 'audioFirst' ? 4900 : 2200),
    );
    if (scenario == 'subtitleError') {
      throw StateError('fixture subtitle unavailable');
    }
    tracks = bundle.subtitleTracks;
  }

  @override
  Future<void> refreshProgress(LearningMaterial material) async {}
  @override
  Future<void> refreshLearning(LearningMaterial material) async {
    await Future<void>.delayed(const Duration(seconds: 4));
  }
}

final class _FixedLoader implements MaterialPlaybackLoader {
  const _FixedLoader(this.bundle);

  final MaterialPlaybackBundle bundle;

  @override
  Future<MaterialPlaybackBundle> load(LearningMaterial material) async =>
      bundle;
}

final class _FixtureDictionaryRepository implements DictionaryRepository {
  @override
  Future<Word> lookupWord(String word) async => Word(
    word: word,
    pronunciations: const WordPronunciations(uk: '', us: ''),
    entries: const [],
  );
}

final class _FakeMaterialRepository implements MaterialRepository {
  const _FakeMaterialRepository(this.material, this.tracks);

  final LearningMaterial material;
  final List<SubtitleTrack> tracks;

  @override
  Future<StoredAudioAsset?> audioAssetForMaterial(String materialId) async =>
      null;

  @override
  Future<InsertMaterialResult> insertAudio({
    required StoredAudioAsset asset,
    required String sourceKey,
    required String title,
    String? sourceFileName,
    required String materialId,
    required DateTime createdAt,
  }) => throw UnsupportedError('Not needed in bookmark playback test.');

  @override
  Future<List<LearningMaterial>> listMaterials() async => [material];

  @override
  Future<void> saveDuration({
    required String materialId,
    required int durationMs,
  }) async {}

  @override
  Future<List<SubtitleTrack>> listSubtitleTracks(String materialId) async =>
      tracks;

  @override
  Future<SubtitleTrack> saveSubtitleTrack(
    SubtitleTrack track, {
    required bool manual,
  }) => throw UnsupportedError('Not needed in bookmark playback test.');
}

class _FixtureSpeech implements SpeechPort {
  @override
  Future<void> speak(String text, String locale) async {}
  @override
  Future<void> stop() async {}
}
