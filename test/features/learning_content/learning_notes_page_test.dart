import 'package:english_learning_player/features/learning_content/domain/personal_learning.dart';
import 'package:english_learning_player/features/learning_content/personal_learning_view_model.dart';

import 'dart:async';

import 'package:english_learning_player/core/audio/speech_playback.dart';
import 'package:english_learning_player/core/db/account_database_providers.dart';
import 'package:english_learning_player/core/db/account_scope.dart';
import 'package:english_learning_player/core/design_system/editorial_theme.dart';
import 'package:english_learning_player/features/dictionary/data/dictionary_repository.dart';
import 'package:english_learning_player/features/dictionary/dictionary_dependencies.dart';
import 'package:english_learning_player/features/dictionary/domain/original_word_context.dart';
import 'package:english_learning_player/features/dictionary/domain/word.dart';
import 'package:english_learning_player/features/learning_content/domain/learning_notes.dart';
import 'package:english_learning_player/features/learning_content/learning_content_repository.dart';
import 'package:english_learning_player/features/learning_content/learning_notes_view_model.dart';
import 'package:english_learning_player/features/learning_content/widgets/learning_notes_page.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import '../../fakes/fake_audio_engine.dart';

const request = (
  ownerId: 'owner-a',
  cloudUid: 'owner-a',
  materialId: 'm',
  materialTitle: 'A news report',
  documentId: null as String?,
);
final revision = LearningRevision(
  materialId: 'm',
  documentId: 'a' * 64,
  generationKey: 'b' * 64,
  importedAtMs: 100,
  isSelected: true,
);
final historical = LearningRevision(
  materialId: 'm',
  documentId: 'c' * 64,
  generationKey: 'b' * 64,
  importedAtMs: 50,
  isSelected: false,
);
const originalContext = OriginalWordContext(
  materialId: 'm',
  materialTitle: 'A news report',
  startMs: 1000,
  endMs: 6000,
  english: 'The proposal is under intense scrutiny.',
  translations: ['這項提案受到嚴格審查。'],
);
const note = LearningNote(
  id: 'word',
  category: LearningNotesCategory.vocabulary,
  displayText: 'scrutiny',
  meaning: '仔細審查；嚴格檢視',
  explanation: '這裡表示仔細審視政策，而非一般的觀看。',
  subtype: 'word',
  lemma: 'scrutiny',
  partOfSpeech: 'noun',
  ipa: '/ˈskruː.tɪ.ni/',
  cefr: 'C1',
  sense: 'careful examination',
  collocations: ['under scrutiny', 'public scrutiny'],
  wordFamily: ['scrutinize'],
  contexts: [
    LearningNoteContext(
      english: 'The proposal is under intense scrutiny.',
      matchedText: 'scrutiny',
      translations: ['這項提案受到嚴格審查。'],
      cueIds: {'cue-1'},
      originalContext: originalContext,
    ),
  ],
  examples: [
    LearningNoteExample('The report is under close scrutiny.', '這份報告受到仔細審查。'),
  ],
);
const expression = LearningNote(
  id: 'phrase',
  category: LearningNotesCategory.expression,
  displayText: 'come under fire',
  meaning: '受到猛烈批評',
  explanation: '用來描述受到公開批評的情境。',
  subtype: 'idiom',
  cefr: 'B2',
  usage: '常用於新聞報導。',
  alternatives: ['face criticism'],
  contexts: [
    LearningNoteContext(
      english: 'The minister came under fire.',
      matchedText: 'came under fire',
      translations: ['部長受到批評。'],
      cueIds: {'cue-2'},
    ),
  ],
  examples: [],
);
const grammar = LearningNote(
  id: 'grammar',
  category: LearningNotesCategory.grammar,
  displayText: 'Relative clauses',
  meaning: '關係子句',
  explanation: '以關係代名詞補充名詞資訊。',
  subtype: 'clause',
  cefr: 'B2',
  grammar: LearningGrammarDetails(
    rule: 'who + verb 修飾人',
    structure: '主詞 + 關係子句 + 主要動詞',
    rewrite: 'The minister faced criticism after proposing the policy.',
    commonMistakes: [
      LearningNoteExample(
        'The minister which proposed the policy',
        '先行詞是人，使用 who。',
      ),
    ],
  ),
  contexts: [
    LearningNoteContext(
      english: 'The minister, who proposed the policy, came under fire.',
      matchedText: 'who proposed the policy',
      translations: ['提出政策的部長受到批評。'],
      cueIds: {'cue-1'},
    ),
  ],
  examples: [
    LearningNoteExample(
      'The journalist who wrote the article won an award.',
      '撰寫文章的記者獲獎。',
    ),
  ],
);
const analysis = LearningNote(
  id: 'sentence',
  category: LearningNotesCategory.sentenceAnalysis,
  displayText: 'Long sentence breakdown',
  meaning: '長難句拆解',
  explanation: '先找主幹，再讀修飾語。',
  subtype: 'complexSentence',
  cefr: null,
  sentenceAnalysis: LearningSentenceDetails(
    mainClause: 'The minister came under fire.',
    steps: [
      LearningSentenceStep('The minister', '主詞：部長'),
      LearningSentenceStep('who proposed the policy', '非限定關係子句，補充部長的背景'),
      LearningSentenceStep('came under fire', '主要動詞及慣用語'),
    ],
  ),
  contexts: [
    LearningNoteContext(
      english: 'The minister, who proposed the policy, came under fire.',
      matchedText: 'The minister, who proposed the policy, came under fire.',
      translations: ['提出政策的部長受到批評。'],
      cueIds: {'cue-2'},
    ),
  ],
  examples: [],
);
LearningNotesState data({
  LearningAvailability availability = LearningAvailability.current,
  int pending = 0,
}) => LearningNotesState(
  availability: availability,
  documentId: revision.documentId,
  notes: const [note, expression, grammar, analysis],
  history: [revision, historical],
  pendingCount: pending,
);

class _Dictionary implements DictionaryRepository {
  int calls = 0;
  bool fail = false;
  @override
  Future<Word> lookupWord(String word) async {
    calls++;
    if (fail) throw StateError('offline');
    return Word(
      word: word,
      pronunciations: const WordPronunciations(),
      entries: const [
        WordEntry(
          partOfSpeech: 'noun',
          definitions: [
            WordDefinition(
              enDefinition: 'Dictionary definition',
              zhDefinition: '字典獨立詞義',
              examples: [],
            ),
          ],
        ),
      ],
    );
  }
}

class _Speech implements SpeechPort {
  final spoken = <String>[];
  @override
  Future<void> speak(String text, String locale) async {
    spoken.add(text);
  }

  @override
  Future<void> stop() async {}
}

final _scopeProvider = NotifierProvider<_Scope, AccountScope>(_Scope.new);

class _Scope extends Notifier<AccountScope> {
  @override
  AccountScope build() => AccountScope('owner-a');
  void change(AccountScope scope) => state = scope;
}

void main() {
  late _Dictionary dictionary;
  late _Speech speech;
  late FakeAudioEngine audio;
  late List<Word> saved;
  OriginalWordContext? savedContext;
  int loads = 0;
  setUp(() {
    dictionary = _Dictionary();
    speech = _Speech();
    audio = FakeAudioEngine({});
    saved = [];
    savedContext = null;
    loads = 0;
  });
  tearDown(() async => audio.dispose());

  Widget app({
    LearningNotesState? state,
    ThemeMode mode = ThemeMode.light,
    double scale = 1,
    bool reader = false,
    bool fail = false,
    bool pendingLoad = false,
    Completer<LearningNotesState>? refreshLoad,
    PersonalLearningSnapshot? personal,
    PersonalLearningActions? personalActions,
  }) => ProviderScope(
    overrides: [
      accountScopeProvider.overrideWith((ref) => ref.watch(_scopeProvider)),
      personalLearningProvider.overrideWith(
        (ref, key) async =>
            personal ?? PersonalLearningSnapshot(canEdit: !reader),
      ),
      if (personalActions != null)
        personalLearningActionsProvider.overrideWithValue(personalActions),
      learningNotesProvider.overrideWith((ref, key) async {
        loads++;
        if (refreshLoad != null && loads > 1) return refreshLoad.future;
        if (fail) throw StateError('offline');
        if (pendingLoad) return Completer<LearningNotesState>().future;
        if (key.documentId != null) {
          return LearningNotesState(
            availability: LearningAvailability.regenerate,
            documentId: key.documentId,
            notes: const [expression, grammar, analysis],
            history: [revision, historical],
          );
        }
        return state ?? data();
      }),
      learningDictionaryContextProvider.overrideWithValue(
        (request, id, index) async => originalContext,
      ),
      dictionaryRepositoryProvider.overrideWith((ref) async => dictionary),
      savedDictionaryWordsProvider.overrideWith((ref) async => []),
      canEditWordBankProvider.overrideWithValue(!reader),
      updateSavedDictionaryWordProvider.overrideWithValue((
        word, {
        required save,
        context,
      }) async {
        if (save) {
          saved.add(word);
          savedContext = context;
        }
      }),
      speechPlaybackProvider.overrideWithValue(SpeechPlayback(audio, speech)),
    ],
    child: MaterialApp(
      theme: EditorialTheme.light,
      darkTheme: EditorialTheme.dark,
      themeMode: mode,
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context)
            .copyWith(textScaler: TextScaler.linear(scale)),
        child: child!,
      ),
      home: const LearningNotesPage(request: request, initialCueId: 'cue-1'),
    ),
  );

  Future<void> expand(WidgetTester tester, String text) async {
    final finder = find.text(text);
    if (finder.evaluate().isEmpty) await tester.scrollUntilVisible(finder, 180);
    await tester.ensureVisible(finder);
    await tester.pumpAndSettle();
    if (finder.hitTestable().evaluate().isEmpty) {
      await tester.scrollUntilVisible(finder.hitTestable(), 160);
      await tester.pumpAndSettle();
    }
    await tester.tap(finder.hitTestable());
    await tester.pumpAndSettle();
  }

  Future<void> bringIntoView(WidgetTester tester, Finder finder) async {
    if (finder.evaluate().isEmpty) await tester.scrollUntilVisible(finder, 150);
    await tester.ensureVisible(finder);
    await tester.pumpAndSettle();
  }

  Future<void> openDeep(WidgetTester tester, String title) async {
    await expand(tester, title);
    final button = find.widgetWithText(OutlinedButton, '深入學習');
    await bringIntoView(tester, button);
    await tester.tap(button.hitTestable());
    await tester.pumpAndSettle();
    expect(find.text('返回教材列表'), findsOneWidget);
  }

  testWidgets(
    'WP-32.6.4 browse, two sentences and deep study restore list state',
    (tester) async {
      await tester.pumpWidget(app());
      await tester.pumpAndSettle();
      expect(find.text('scrutiny'), findsOneWidget);
      expect(find.textContaining('/ˈskruː.tɪ.ni/'), findsOneWidget);
      expect(find.byTooltip('朗讀 scrutiny'), findsOneWidget);
      expect(find.byKey(const ValueKey('preview-original-word')), findsNothing);
      await expand(tester, 'scrutiny');
      expect(
        find.byKey(const ValueKey('preview-original-word')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('preview-example-word')),
        findsOneWidget,
      );
      expect(find.text('AI 語境解說'), findsNothing);
      expect(find.text('常見搭配'), findsNothing);
      final deepButton = find.byKey(const ValueKey('deep-study-button-word'));
      await bringIntoView(tester, deepButton);
      final before = tester.getCenter(deepButton);
      await tester.tap(deepButton.hitTestable());
      await tester.pumpAndSettle();
      expect(find.text('返回教材列表'), findsOneWidget);
      expect(find.byKey(const ValueKey('preview-example-word')), findsNothing);
      await bringIntoView(tester, find.text('常見搭配'));
      expect(find.text('under scrutiny'), findsOneWidget);
      await tester.tap(find.text('返回教材列表'));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('preview-example-word')),
        findsOneWidget,
      );
      expect(tester.getCenter(deepButton), before);
      expect(find.text('返回教材列表'), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'three-layer sentence preview shows original once when expanded',
    (tester) async {
      await tester.pumpWidget(app());
      await tester.pumpAndSettle();
      await tester.tap(find.text('長難句 (1)'));
      await tester.pumpAndSettle();
      final source = find.text(analysis.contexts.first.english);
      expect(source, findsOneWidget);
      await expand(tester, 'Long sentence breakdown');
      expect(source, findsOneWidget);
      expect(
        find.byKey(const ValueKey('preview-original-sentence')),
        findsOneWidget,
      );
      expect(find.text('句子主幹（AI 分析）'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('preview-example-sentence')),
        findsNothing,
      );
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('WP-32.6.4 missing example never creates synthetic content', (
    tester,
  ) async {
    await tester.pumpWidget(app());
    await tester.pumpAndSettle();
    await tester.tap(find.text('片語 (1)'));
    await tester.pumpAndSettle();
    await expand(tester, 'come under fire');
    expect(find.text('尚未提供延伸例句'), findsOneWidget);
    expect(find.byKey(const ValueKey('preview-example-phrase')), findsNothing);
    expect(
      find.byKey(const ValueKey('preview-original-phrase')),
      findsOneWidget,
    );
  });

  testWidgets(
    'T-LC-06 switches categories and opening-cue filter without reloading',
    (tester) async {
      await tester.pumpWidget(app());
      await tester.pumpAndSettle();
      expect(find.text('scrutiny'), findsOneWidget);
      expect(find.text('come under fire'), findsNothing);
      await tester.tap(find.text('片語 (1)'));
      await tester.pumpAndSettle();
      expect(find.text('come under fire'), findsOneWidget);
      await tester.tap(find.text('開啟筆記時的字幕'));
      await tester.pumpAndSettle();
      expect(find.text('這段字幕沒有此類學習重點。'), findsOneWidget);
      await tester.tap(find.text('單字 (1)'));
      await tester.pumpAndSettle();
      expect(find.text('scrutiny'), findsOneWidget);
      expect(loads, 1);
      expect(dictionary.calls, 0);
    },
  );

  testWidgets('T-LC-06 keeps notes visible while content refreshes', (
    tester,
  ) async {
    final refreshLoad = Completer<LearningNotesState>();
    await tester.pumpWidget(app(refreshLoad: refreshLoad));
    await tester.pumpAndSettle();
    expect(find.text('scrutiny'), findsOneWidget);

    await tester.tap(find.byTooltip('重新載入教材'));
    await tester.pump();
    await tester.pump();

    expect(find.byType(CircularProgressIndicator), findsNothing);
    expect(find.text('scrutiny'), findsOneWidget);

    refreshLoad.complete(data());
    await tester.pumpAndSettle();
    expect(find.text('scrutiny'), findsOneWidget);
    expect(loads, 2);
  });

  testWidgets('T-LC-06 shows progress during the initial content load', (
    tester,
  ) async {
    await tester.pumpWidget(app(pendingLoad: true));
    await tester.pump();

    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    expect(find.text('scrutiny'), findsNothing);

    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
    'T-LC-06 expands authentic context, generated examples and dictionary save uses real word',
    (tester) async {
      await tester.pumpWidget(app());
      await tester.pumpAndSettle();
      await openDeep(tester, 'scrutiny');
      final original = find.text(originalContext.english);
      await bringIntoView(tester, original);
      expect(original, findsOneWidget);
      expect(find.text('出現詞句：scrutiny'), findsOneWidget);
      final examples = find.text('AI 自造例句（非原始字幕）');
      await bringIntoView(tester, examples);
      expect(examples, findsOneWidget);
      final speak = find.byTooltip('朗讀 AI 英文例句');
      await bringIntoView(tester, speak);
      await tester.tap(speak);
      await tester.pumpAndSettle();
      expect(speech.spoken, ['The report is under close scrutiny.']);
      final lookup = find.text('查字典／收藏');
      await bringIntoView(tester, lookup);
      await tester.tap(lookup);
      await tester.pumpAndSettle();
      expect(dictionary.calls, 1);
      expect(find.textContaining('字典獨立詞義'), findsOneWidget);
      await tester.tap(find.text('加入單字庫'));
      await tester.pumpAndSettle();
      expect(
        saved.single.entries.single.definitions.single.zhDefinition,
        '字典獨立詞義',
      );
      expect(savedContext?.english, originalContext.english);
    },
  );

  testWidgets(
    'T-LC-06 reader cannot save; offline dictionary does not erase learning notes',
    (tester) async {
      await tester.pumpWidget(app(reader: true));
      await tester.pumpAndSettle();
      await openDeep(tester, 'scrutiny');
      await bringIntoView(tester, find.text('查字典／收藏'));
      await tester.tap(find.text('查字典／收藏'));
      await tester.pumpAndSettle();
      expect(find.text('唯讀帳號'), findsOneWidget);
      expect(saved, isEmpty);
      await tester.tap(find.byTooltip('關閉單字查詢'));
      await tester.pumpAndSettle();
      dictionary.fail = true;
      await tester.tap(find.text('查字典／收藏'));
      await tester.pumpAndSettle();
      expect(find.text('目前無法取得單字資料，請檢查網路後重試。'), findsOneWidget);
      await tester.tap(find.byTooltip('關閉單字查詢'));
      await tester.pumpAndSettle();
      expect(find.text('scrutiny'), findsOneWidget);
    },
  );

  testWidgets('T-LC-06 empty, pending, invalid, stale and retry states', (
    tester,
  ) async {
    Future<void> render(Widget child) async {
      await tester.pumpWidget(const SizedBox());
      await tester.pumpWidget(child);
      await tester.pumpAndSettle();
    }

    await render(app(state: const LearningNotesState()));
    expect(find.textContaining('尚未匯入學習教材'), findsOneWidget);
    await render(app(state: const LearningNotesState(pendingCount: 2)));
    expect(find.textContaining('有 2 份教材等待字幕匹配'), findsOneWidget);
    await render(
      app(
        state: const LearningNotesState(
          availability: LearningAvailability.invalid,
        ),
      ),
    );
    expect(find.textContaining('教材資料無效'), findsOneWidget);
    await render(
      app(state: data(availability: LearningAvailability.regenerate)),
    );
    expect(find.textContaining('需重新生成'), findsOneWidget);
    expect(find.text('開啟筆記時的字幕'), findsNothing);
    await render(app(fail: true));
    expect(find.text('無法載入學習教材'), findsOneWidget);
    await tester.tap(find.text('重試'));
    await tester.pumpAndSettle();
    expect(find.text('無法載入學習教材'), findsOneWidget);
  });

  testWidgets('T-LC-06 history preview and return does not change current', (
    tester,
  ) async {
    await tester.pumpWidget(app());
    await tester.pumpAndSettle();
    await tester.tap(find.text('歷史版本 (2)'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('版本 cccccccc'));
    await tester.pumpAndSettle();
    expect(find.text('歷史版本預覽'), findsOneWidget);
    expect(find.textContaining('需重新生成'), findsOneWidget);
    await tester.tap(find.text('片語 (1)'));
    await tester.pumpAndSettle();
    expect(find.text('come under fire'), findsOneWidget);
    await tester.tap(find.text('回到目前版本'));
    await tester.pumpAndSettle();
    expect(find.text('目前版本'), findsOneWidget);
  });

  testWidgets(
    'T-LC-06 account switch removes notes and active dictionary dialog',
    (tester) async {
      await tester.pumpWidget(app());
      await tester.pumpAndSettle();
      await openDeep(tester, 'scrutiny');
      await bringIntoView(tester, find.text('查字典／收藏'));
      await tester.tap(find.text('查字典／收藏'));
      await tester.pumpAndSettle();
      final container = ProviderScope.containerOf(
        tester.element(find.byType(LearningNotesPage)),
      );
      container.read(_scopeProvider.notifier).change(AccountScope('owner-b'));
      await tester.pumpAndSettle();
      expect(find.text('加入單字庫'), findsNothing);
      expect(find.text('帳號或教材已變更。'), findsOneWidget);
      expect(saved, isEmpty);
    },
  );

  testWidgets('T-LC-06 keyboard focus, accessible labels and target sizes', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    await tester.pumpWidget(app());
    await tester.pumpAndSettle();
    await expectLater(tester, meetsGuideline(labeledTapTargetGuideline));
    await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pumpAndSettle();
    expect(FocusManager.instance.primaryFocus, isNotNull);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(loads, 2);
    semantics.dispose();
  });

  testWidgets(
    'T-LC-06 grammar displays rule, structure, rewrite and mistake separately from original',
    (tester) async {
      await tester.pumpWidget(app());
      await tester.pumpAndSettle();
      await bringIntoView(tester, find.text('文法 (1)'));
      await tester.tap(find.text('文法 (1)'));
      await tester.pumpAndSettle();
      await openDeep(tester, 'Relative clauses');
      await bringIntoView(tester, find.text('文法規則（AI）'));
      expect(find.text('who + verb 修飾人'), findsOneWidget);
      expect(find.text('主詞 + 關係子句 + 主要動詞'), findsOneWidget);
      await bringIntoView(tester, find.text('AI 改寫（非原始字幕）'));
      expect(find.text(grammar.grammar!.rewrite), findsOneWidget);
      await bringIntoView(tester, find.text('常見錯誤與說明（AI）'));
      expect(find.text('先行詞是人，使用 who。'), findsOneWidget);
      await bringIntoView(tester, find.byTooltip('朗讀字幕原句'));
      await tester.tap(find.byTooltip('朗讀字幕原句'));
      await tester.pumpAndSettle();
      expect(speech.spoken, [grammar.contexts.single.english]);
      expect(find.text('查字典／收藏'), findsNothing);
      expect(dictionary.calls, 0);
    },
  );

  testWidgets(
    'T-LC-06 long sentence displays ordered steps and original separately',
    (tester) async {
      await tester.pumpWidget(app());
      await tester.pumpAndSettle();
      await tester.tap(find.text('長難句 (1)'));
      await tester.pumpAndSettle();
      await openDeep(tester, 'Long sentence breakdown');
      await bringIntoView(tester, find.text('句子主幹（AI 分析）'));
      expect(find.text('The minister came under fire.'), findsOneWidget);
      await bringIntoView(tester, find.text('步驟 3'));
      expect(find.text('步驟 1'), findsOneWidget);
      expect(find.text('步驟 2'), findsOneWidget);
      expect(find.text('非限定關係子句，補充部長的背景'), findsOneWidget);
      await bringIntoView(tester, find.text(analysis.contexts.single.english));
      expect(find.text(analysis.contexts.single.english), findsOneWidget);
      expect(find.text('查字典／收藏'), findsNothing);
    },
  );

  testWidgets(
    'T-LC-06 manual CEFR and cue filters combine, no repository reload',
    (tester) async {
      await tester.pumpWidget(app());
      await tester.pumpAndSettle();
      Future<void> level(String text) async {
        final dropdown = find.byKey(const ValueKey('learning-level-filter'));
        await bringIntoView(tester, dropdown);
        await tester.tap(dropdown);
        await tester.pumpAndSettle();
        await tester.tap(find.text(text).last);
        await tester.pumpAndSettle();
      }

      await level('B2');
      expect(find.text('單字 (0)'), findsOneWidget);
      expect(find.text('文法 (1)'), findsOneWidget);
      await tester.tap(find.text('文法 (1)'));
      await tester.pumpAndSettle();
      expect(find.text('Relative clauses'), findsOneWidget);
      await tester.tap(find.text('開啟筆記時的字幕'));
      await tester.pumpAndSettle();
      expect(find.text('片語 (0)'), findsOneWidget);
      expect(find.text('Relative clauses'), findsOneWidget);
      await level('未分級');
      expect(find.text('文法 (0)'), findsOneWidget);
      expect(find.text('沒有符合難度篩選的學習重點。'), findsOneWidget);
      await tester.tap(find.text('開啟筆記時的字幕'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('長難句 (1)'));
      await tester.pumpAndSettle();
      expect(find.text('Long sentence breakdown'), findsOneWidget);
      expect(loads, 1);
    },
  );

  testWidgets(
    'T-LC-06 stale grammar and analysis remain readable without cue filtering',
    (tester) async {
      await tester.pumpWidget(
        app(state: data(availability: LearningAvailability.regenerate)),
      );
      await tester.pumpAndSettle();
      expect(find.textContaining('需重新生成'), findsOneWidget);
      expect(find.text('開啟筆記時的字幕'), findsNothing);
      await tester.tap(find.text('長難句 (1)'));
      await tester.pumpAndSettle();
      await openDeep(tester, 'Long sentence breakdown');
      await bringIntoView(tester, find.text('句子主幹（AI 分析）'));
      expect(find.text('The minister came under fire.'), findsOneWidget);
    },
  );

  testWidgets(
    'T-LC-09 choose CEFR and recommendation, persist explicit settings action',
    (tester) async {
      LearnerProfile? result;
      await tester.pumpWidget(
        app(
          personalActions: PersonalLearningActions(
            setProfile: (_, profile) async {
              result = profile;
            },
            update: (_, _, _, {status, saved}) async {},
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('個人化學習設定'));
      await tester.pumpAndSettle();
      final level = find.byKey(const ValueKey('learner-cefr'));
      await tester.ensureVisible(level);
      await tester.tap(level);
      await tester.pumpAndSettle();
      await tester.tap(find.text('B1').last);
      await tester.pumpAndSettle();
      expect(
        tester.widget<SwitchListTile>(find.byType(SwitchListTile)).value,
        isTrue,
      );
      await tester.tap(find.text('儲存設定'));
      await tester.pumpAndSettle();
      expect(result?.level, LearnerCefr.b1);
      expect(result?.recommended, isTrue);
    },
  );

  testWidgets(
    'T-LC-09 study status and non-vocabulary bookmark explicit commands',
    (tester) async {
      final calls = <Object?>[];
      await tester.pumpWidget(
        app(
          personalActions: PersonalLearningActions(
            setProfile: (_, _) async {},
            update: (req, doc, id, {status, saved}) async {
              calls.add([req.materialId, doc, id, status, saved]);
            },
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('片語 (1)'));
      await tester.pumpAndSettle();
      await openDeep(tester, 'come under fire');
      final dropdown = find.byKey(const ValueKey('study-status-phrase'));
      await bringIntoView(tester, dropdown);
      await tester.tap(dropdown);
      await tester.pumpAndSettle();
      await tester.tap(find.text('待複習').last);
      await tester.pumpAndSettle();
      expect(calls.single, [
        'm',
        revision.documentId,
        'phrase',
        StudyStatus.review,
        null,
      ]);
      final save = find.text('收藏學習重點');
      await bringIntoView(tester, save);
      await tester.tap(save.hitTestable());
      await tester.pumpAndSettle();
      expect(calls.last, ['m', revision.documentId, 'phrase', null, true]);
      expect(dictionary.calls, 0);
    },
  );

  testWidgets(
    'T-LC-09 saved and review filters, unresolved record and read-only history',
    (tester) async {
      final personal = PersonalLearningSnapshot(
        profile: const LearnerProfile(level: LearnerCefr.b1, recommended: true),
        entries: {
          'phrase': const PersonalLearningEntry(
            itemId: 'phrase',
            category: LearningNotesCategory.expression,
            title: 'come under fire',
            meaning: '受到批評',
            status: StudyStatus.review,
            saved: true,
            updatedAtMs: 1,
          ),
          'removed': const PersonalLearningEntry(
            itemId: 'removed',
            category: LearningNotesCategory.grammar,
            title: 'Former grammar',
            meaning: '舊文法',
            status: StudyStatus.mastered,
            saved: true,
            updatedAtMs: 1,
          ),
        },
      );
      await tester.pumpWidget(app(personal: personal));
      await tester.pumpAndSettle();
      expect(find.text('我的程度：B1'), findsOneWidget);
      final dropdown = find.byKey(const ValueKey('learning-study-filter'));
      await bringIntoView(tester, dropdown);
      await tester.tap(dropdown);
      await tester.pumpAndSettle();
      await tester.tap(find.text('已收藏（非單字）').last);
      await tester.pumpAndSettle();
      expect(find.text('單字 (0)'), findsOneWidget);
      expect(find.text('片語 (1)'), findsOneWidget);
      await tester.tap(find.text('片語 (1)'));
      await tester.pumpAndSettle();
      expect(find.text('come under fire'), findsOneWidget);
      await bringIntoView(tester, find.text('有 1 項學習紀錄待定位'));
      await tester.tap(find.text('有 1 項學習紀錄待定位'));
      await tester.pumpAndSettle();
      expect(find.textContaining('Former grammar'), findsOneWidget);
      await tester.tap(find.text('關閉'));
      await tester.pumpAndSettle();
      await bringIntoView(tester, find.text('歷史版本 (2)'));
      await tester.tap(find.text('歷史版本 (2)'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('版本 cccccccc'));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('learning-study-filter')), findsNothing);
      await openDeep(tester, 'come under fire');
      expect(find.byKey(const ValueKey('study-status-phrase')), findsNothing);
    },
  );

  testWidgets(
    'T-LC-09 readonly learner settings and account change close access',
    (tester) async {
      await tester.pumpWidget(app(reader: true));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('個人化學習設定'));
      await tester.pumpAndSettle();
      expect(find.text('唯讀帳號，無法修改。'), findsOneWidget);
      expect(find.text('儲存設定'), findsNothing);
      final container = ProviderScope.containerOf(
        tester.element(find.byType(LearningNotesPage)),
      );
      container.read(_scopeProvider.notifier).change(AccountScope('owner-b'));
      await tester.pumpAndSettle();
      expect(find.text('帳號或教材已變更。'), findsOneWidget);
      expect(find.byKey(const ValueKey('learner-cefr')), findsNothing);
    },
  );

  for (final width in [320.0, 390.0, 600.0, 900.0, 1280.0]) {
    for (final scale in [1.0, 1.3, 2.0]) {
      for (final mode in [ThemeMode.light, ThemeMode.dark]) {
        testWidgets('T-LC-06 layout $width px $scale ${mode.name}', (
          tester,
        ) async {
          tester.view.devicePixelRatio = 1;
          tester.view.physicalSize = Size(width, 844);
          addTearDown(tester.view.resetDevicePixelRatio);
          addTearDown(tester.view.resetPhysicalSize);
          await tester.pumpWidget(app(mode: mode, scale: scale));
          await tester.pumpAndSettle();
          await openDeep(tester, 'scrutiny');
          await bringIntoView(tester, find.text('AI 自造例句（非原始字幕）'));
          expect(tester.takeException(), isNull);
          await tester.tap(find.text('返回教材列表'));
          await tester.pumpAndSettle();
          await tester.drag(find.byType(ListView).first, const Offset(0, 3000));
          await tester.pumpAndSettle();
          await bringIntoView(tester, find.text('文法 (1)'));
          await tester.tap(find.text('文法 (1)').hitTestable());
          await tester.pumpAndSettle();
          await openDeep(tester, 'Relative clauses');
          await bringIntoView(tester, find.text('常見錯誤與說明（AI）'));
          expect(tester.takeException(), isNull);
          await tester.tap(find.text('返回教材列表'));
          await tester.pumpAndSettle();
          await tester.drag(find.byType(ListView).first, const Offset(0, 4000));
          await tester.pumpAndSettle();
          await bringIntoView(tester, find.text('長難句 (1)'));
          await tester.tap(find.text('長難句 (1)').hitTestable());
          await tester.pumpAndSettle();
          await openDeep(tester, 'Long sentence breakdown');
          await bringIntoView(tester, find.text('步驟 3'));
          expect(tester.takeException(), isNull);
        });
      }
    }
  }

  for (final sample in [
    (
      name: 'mobile_dark',
      size: const Size(390, 844),
      mode: ThemeMode.dark,
      category: '單字 (1)',
      title: 'scrutiny',
      detail: null as String?,
    ),
    (
      name: 'desktop_light',
      size: const Size(900, 900),
      mode: ThemeMode.light,
      category: '單字 (1)',
      title: 'scrutiny',
      detail: null as String?,
    ),
    (
      name: 'grammar_mobile_light',
      size: const Size(390, 844),
      mode: ThemeMode.light,
      category: '文法 (1)',
      title: 'Relative clauses',
      detail: '句型結構（AI）',
    ),
    (
      name: 'sentence_desktop_dark',
      size: const Size(900, 900),
      mode: ThemeMode.dark,
      category: '長難句 (1)',
      title: 'Long sentence breakdown',
      detail: '步驟 3',
    ),
  ]) {
    testWidgets('learning notes golden ${sample.name}', (tester) async {
      await tester.runAsync(() async {
        for (final entry in {
          'Inter': 'Inter.ttf',
          'Source Serif 4': 'SourceSerif4.ttf',
          'Noto Sans TC': 'NotoSansTC.ttf',
          'MaterialIcons': 'fonts/MaterialIcons-Regular.otf',
        }.entries) {
          final loader = FontLoader(entry.key)
            ..addFont(
              rootBundle.load(
                entry.key == 'MaterialIcons'
                    ? entry.value
                    : 'assets/fonts/${entry.value}',
              ),
            );
          await loader.load();
        }
      });
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = sample.size;
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      await tester.pumpWidget(app(mode: sample.mode));
      await tester.pumpAndSettle();
      await tester.tap(find.text(sample.category));
      await tester.pumpAndSettle();
      if (sample.detail == null) {
        await expand(tester, sample.title);
      } else {
        await openDeep(tester, sample.title);
      }
      if (sample.detail != null) {
        await bringIntoView(tester, find.text(sample.detail!));
      }
      expect(tester.takeException(), isNull);
      await expectLater(
        find.byType(LearningNotesPage),
        matchesGoldenFile('goldens/learning_notes_${sample.name}.png'),
      );
    });
  }
}
