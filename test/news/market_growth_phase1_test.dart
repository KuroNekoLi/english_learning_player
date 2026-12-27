import 'package:english_learning_player/features/listening_edition/presentation/today/commuter_hero_card.dart';

import 'dart:convert';

import 'package:english_learning_player/app/adaptive_app_shell.dart';
import 'package:english_learning_player/core/account/account_scope_providers.dart';
import 'package:english_learning_player/features/listening_edition/data/edition_repository.dart';
import 'package:english_learning_player/features/listening_edition/providers/edition_view_model.dart';
import 'package:english_learning_player/features/listening_edition/presentation/today/commuter_onboarding_card.dart';
import 'package:english_learning_player/features/listening_edition/providers/commuter_playlist.dart';
import 'package:english_learning_player/features/listening_edition/domain/daily_catalog.dart';
import 'package:english_learning_player/features/listening_edition/domain/news_catalog.dart';
import 'package:english_learning_player/features/listening_edition/providers/news_view_model.dart';
import 'package:english_learning_player/features/listening_edition/data/shared_newsroom_client.dart';
import 'package:english_learning_player/features/listening_edition/presentation/practice/unified_review_view.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

Article _makeArticle({
  required int id,
  required String materialId,
  required String kind,
  required int wpm,
  required int durationMs,
  String voice = 'authentic',
}) {
  const words =
      'One two three four five six seven eight nine ten eleven twelve '
      'thirteen fourteen fifteen sixteen seventeen eighteen nineteen twenty '
      'twenty-one twenty-two twenty-three twenty-four twenty-five twenty-six '
      'twenty-seven twenty-eight twenty-nine thirty thirty-one thirty-two '
      'thirty-three thirty-four thirty-five thirty-six thirty-seven '
      'thirty-eight thirty-nine forty forty-one forty-two forty-three.';
  final third = durationMs ~/ 3;
  String fmt(int ms) {
    final s = ms ~/ 1000;
    final rem = ms % 1000;
    return '00:${(s ~/ 60).toString().padLeft(2, '0')}:'
        '${(s % 60).toString().padLeft(2, '0')},${rem.toString().padLeft(3, '0')}';
  }

  final srt =
      '1\n00:00:00,000 --> ${fmt(third)}\n$words\n第一句。\n\n'
      '2\n${fmt(third)} --> ${fmt(third * 2)}\n$words\n第二句。\n\n'
      '3\n${fmt(third * 2)} --> ${fmt(durationMs)}\n$words\n第三句。\n';
  return Article.parse({
    'id': id,
    'materialId': materialId,
    'editionId': '1' * 20,
    'issuedAt': '2026-12-26T00:00:00+08:00',
    'kind': kind,
    'publisher': kind == 'podcast' ? 'ELP Original' : 'BBC',
    'sourceTitle': 'Source $materialId',
    'sound': true,
    'srt': srt,
    'cover': '',
    'audioSha256': 'a' * 64,
    'subtitleSha256': 'b' * 64,
    'name': 'Story $materialId',
    'analysis': {
      'version': 1,
      'analyzer': 'v1',
      'voice': voice,
      'pace': {'words': 45, 'spanMs': durationMs, 'wpm': wpm, 'coverage': 0.9},
    },
  }, shared: true);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final slowNews = DailyEntry(
    DateTime.utc(2026, 12, 26),
    article: _makeArticle(
      id: 201,
      materialId: 'news_slow',
      kind: 'news',
      wpm: 120,
      durationMs: 120000,
    ),
  );
  final fastNews = DailyEntry(
    DateTime.utc(2026, 12, 26),
    article: _makeArticle(
      id: 202,
      materialId: 'news_fast',
      kind: 'news',
      wpm: 185,
      durationMs: 120000,
    ),
  );
  final origPodcast = DailyEntry(
    DateTime.utc(2026, 12, 26),
    article: _makeArticle(
      id: 203,
      materialId: 'orig_pod',
      kind: 'podcast',
      wpm: 145,
      durationMs: 90000,
      voice: 'synthetic',
    ),
  );

  test('guest commuter queue only includes playable podcasts, never news', () {
    final queue = buildDailyCommuterQueue([
      slowNews,
      fastNews,
      origPodcast,
    ], signedIn: false);
    expect(queue.map((e) => e.article!.issue!.materialId), ['orig_pod']);
  });

  test(
    'signed-in commuter queue respects pace and excludes unrelated podcasts',
    () {
      final easy = buildDailyCommuterQueue(
        [fastNews, slowNews, origPodcast],
        signedIn: true,
        paceGoal: 'easy',
        targetMinutes: 5,
      );
      expect(easy.map((e) => e.article!.issue!.materialId), [
        'news_slow',
        'news_fast',
      ]);

      final challenge = buildDailyCommuterQueue(
        [slowNews, fastNews, origPodcast],
        signedIn: true,
        paceGoal: 'challenge',
        targetMinutes: 5,
      );
      expect(challenge.map((e) => e.article!.issue!.materialId), [
        'news_fast',
        'news_slow',
      ]);
      expect(estimateQueueMinutes(challenge), 4);
    },
  );

  test('long first recordings cannot hide shorter stories', () {
    final long = DailyEntry(
      null,
      article: _makeArticle(
        id: 209,
        materialId: 'long',
        kind: 'news',
        wpm: 125,
        durationMs: 622000,
      ),
    );
    expect(buildDailyCommuterQueue([long, slowNews], signedIn: true), [
      slowNews,
    ]);
    expect(buildDailyCommuterQueue([long], signedIn: true), isEmpty);
    expect(buildDailyCommuterQueue([long, origPodcast], signedIn: true), [
      origPodcast,
    ]);
  });

  test(
    'commuterQueueProvider advances, stops, and resets on account switch',
    () {
      final scope = NotifierProvider<_TestScope, AccountScope>(_TestScope.new);
      final container = ProviderContainer(
        overrides: [
          accountScopeProvider.overrideWith((ref) => ref.watch(scope)),
        ],
      );
      addTearDown(container.dispose);

      final notifier = container.read(commuterQueueProvider.notifier);
      notifier.start([slowNews, origPodcast]);
      expect(container.read(commuterQueueProvider).active, isTrue);
      expect(
        container.read(commuterQueueProvider).current?.article?.id,
        slowNews.article!.id,
      );

      final next = notifier.advance();
      expect(next?.article?.id, origPodcast.article!.id);

      container.read(scope.notifier).switchTo('bob');
      expect(container.read(commuterQueueProvider).active, isFalse);
      expect(container.read(commuterQueueProvider).items, isEmpty);
    },
  );

  test(
    'guest bookmarks transfer once to first account and never leak to second',
    () async {
      SharedPreferences.setMockInitialValues({
        EditionRepository.journalKey('local-default'): jsonEncode({
          'saved': ['vocab/2026-12-26/abc'],
          'done': ['story-203-orig'],
          'learned': <String>[],
          'reviewAfter': <String, int>{},
        }),
      });
      final repo = await EditionRepository.open();

      final aliceData = repo.forProfile('alice').claimGuestProgress();
      expect(aliceData, isNotNull);
      expect(aliceData!['saved'], ['vocab/2026-12-26/abc']);
      expect(aliceData['done'], ['story-203-orig']);

      final bobData = repo.forProfile('bob').claimGuestProgress();
      expect(bobData, isNull);
      expect(repo.forProfile('bob').read(), isEmpty);
      expect(repo.forProfile('local-default').read()['saved'], isEmpty);
    },
  );

  testWidgets(
    'hero adapts to 320px, large type and desktop without clipping actions',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      final repo = await EditionRepository.open();
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      for (final width in [320.0, 390.0, 1200.0]) {
        tester.view.physicalSize = Size(width, 850);
        await tester.pumpWidget(
          ProviderScope(
            overrides: [editionRepositoryProvider.overrideWithValue(repo)],
            child: MaterialApp(
              theme: width == 320 ? ThemeData.dark() : ThemeData.light(),
              home: Scaffold(
                body: MediaQuery(
                  data: MediaQueryData(
                    size: Size(width, 850),
                    textScaler: TextScaler.linear(width == 320 ? 2 : 1),
                  ),
                  child: SingleChildScrollView(
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 18),
                      child: CommuterHeroCard(
                        rows: [origPodcast, slowNews],
                        signedIn: true,
                        onSignIn: () {},
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(find.text('開始播放'), findsOneWidget);
        expect(find.textContaining('偏好'), findsOneWidget);
      }
    },
  );

  testWidgets('CommuterOnboardingCard persists pace and minutes choice', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    final repo = await EditionRepository.open();
    late ProviderContainer container;
    await tester.pumpWidget(
      ProviderScope(
        overrides: [editionRepositoryProvider.overrideWithValue(repo)],
        child: Consumer(
          builder: (context, ref, _) {
            container = ProviderScope.containerOf(context);
            return const MaterialApp(
              home: Scaffold(body: CommuterOnboardingCard()),
            );
          },
        ),
      ),
    );
    await tester.tap(find.text('輕鬆入門'));
    await tester.tap(find.text('10 分鐘'));
    await tester.tap(find.text('套用設定'));
    await tester.pumpAndSettle();

    final journal = container.read(editionProvider);
    expect(journal.onboardingDone, isTrue);
    expect(journal.paceGoal, 'easy');
    expect(journal.dailyMinutesGoal, 10);
    expect(journal.personalRecommendations, isTrue);
  });

  testWidgets(
    'UnifiedReviewView switches between Newsroom review and WordBank',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      final repo = await EditionRepository.open();
      await tester.pumpWidget(
        ProviderScope(
          overrides: [editionRepositoryProvider.overrideWithValue(repo)],
          child: const MaterialApp(
            home: Scaffold(
              body: SingleChildScrollView(child: UnifiedReviewView(items: [])),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('新聞與片語'), findsOneWidget);
      expect(find.text('單字庫'), findsOneWidget);
      expect(find.text('把沒聽懂的那一句留下來。'), findsOneWidget);
    },
  );

  testWidgets('AdaptiveAppShell renders streamlined 4 primary destinations', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    final repo = await EditionRepository.open();
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          editionRepositoryProvider.overrideWithValue(repo),
          accountScopeProvider.overrideWithValue(AccountScope('local-default')),
          newsProvider.overrideWith(() => _EmptyNewsCatalog()),
        ],
        child: const MaterialApp(
          home: AdaptiveAppShell(
            library: Scaffold(body: Text('LIB')),
            settings: Scaffold(body: Text('SETTINGS')),
            signedIn: false,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('今日'), findsOneWidget);
    expect(find.text('複習'), findsOneWidget);
    expect(find.text('節目庫'), findsOneWidget);
    expect(find.text('我的'), findsOneWidget);
    expect(find.text('查句'), findsNothing);
    expect(find.text('登入聽新聞'), findsOneWidget);
  });

  test('publicNewsTeasersProvider reactively emits teasers after newsProvider loads', () async {
    const sample = NewsTeaser(
      materialId: 'bbc_teaser_1',
      title: 'Rate Cut Signals',
      standfirst: '央行訊號',
      publisher: 'BBC',
      category: '財經',
      duration: '02:10',
      issuedAt: null,
      wpm: 155,
    );
    final container = ProviderContainer(
      overrides: [
        newsProvider.overrideWith(() => _TeaserNewsCatalog([sample])),
      ],
    );
    addTearDown(container.dispose);

    expect(container.read(publicNewsTeasersProvider), isEmpty);
    await container.read(newsProvider.future);
    expect(container.read(publicNewsTeasersProvider).map((t) => t.materialId), [
      'bbc_teaser_1',
    ]);
  });
}

class _EmptyNewsCatalog extends NewsCatalog {
  @override
  Future<List<Article>> build() async => const [];
}

class _TeaserNewsCatalog extends NewsCatalog {
  _TeaserNewsCatalog(this._sampleTeasers);
  final List<NewsTeaser> _sampleTeasers;
  List<NewsTeaser> _loaded = const [];

  @override
  List<NewsTeaser> get teasers => _loaded;

  @override
  Future<List<Article>> build() async {
    await Future<void>.delayed(Duration.zero);
    _loaded = _sampleTeasers;
    return const [];
  }
}

class _TestScope extends Notifier<AccountScope> {
  @override
  AccountScope build() => AccountScope('alice');

  void switchTo(String uid) => state = AccountScope(uid);
}
