import 'package:flutter_test/flutter_test.dart';
import 'package:english_learning_player/features/listening_edition/domain/news_catalog.dart';
import 'package:english_learning_player/features/listening_edition/providers/news_view_model.dart';
import 'package:english_learning_player/features/listening_edition/presentation/practice/gap_page.dart';
import 'package:english_learning_player/features/listening_edition/providers/edition_view_model.dart';
import 'package:english_learning_player/features/listening_edition/data/edition_repository.dart';
import 'package:english_learning_player/features/listening_edition/providers/practice_view_model.dart';
import 'package:english_learning_player/core/audio/audio_engine_provider.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../fakes/fake_audio_engine.dart';

const srt = """1
00:00:00,000 --> 00:00:03,200
When it comes to rail,
the city wants quieter trains.
談到鐵路，市府希望列車更安靜。

2
00:00:04,100 --> 00:00:06,500
Passengers welcome the change.
乘客歡迎這項改變。

3
00:00:06,500 --> 00:00:09,100
Local businesses expect shorter journeys.
當地商家預期旅程時間會縮短。
""";
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final a = Article.parse(subtitleData('Rail', srt));
  final b = Article.parse(
    subtitleData('Train', srt.replaceAll('rail', 'trains')),
  );
  test(
    'SRT-only imports join English lines and preserve accurate source times',
    () {
      expect(a.playable, false);
      expect(
        a.story.lines.first.english,
        'When it comes to rail, the city wants quieter trains.',
      );
      expect(a.starts, [0, 4100, 6500]);
      expect(a.duration, '00:09');
      expect(a.id, Article.parse(subtitleData('renamed', srt)).id);
      expect(a.id, isNot(b.id));
      expect(
        () => Article.parse(subtitleData('bad', 'broken')),
        throwsFormatException,
      );
    },
  );
  test('Search locates actual lines and contexts in both languages', () {
    expect(findLines([a, b], '  WHEN IT comes to ').map((h) => h.article.id), [
      a.id,
      b.id,
    ]);
    expect(findLines([a, b], '商家').first.index, 2);
    expect(findLines([a, b], '    '), isEmpty);
  });
  test('Generated options and solutions come only from this transcript', () {
    final gaps = makeGaps(a, 1);
    expect(gaps, hasLength(3));
    expect(gaps.first.hit.index, 1);
    for (final g in gaps) {
      expect(g.options.toSet(), hasLength(3));
      expect(g.options, contains(g.missing));
      expect(
        g.masked.replaceFirst('_____', g.missing),
        g.hit.clip.line.english,
      );
      expect(g.options.every(srt.toLowerCase().contains), true);
    }
  });
  test(
    'A saved sentence returns at local midnight even across a year boundary',
    () async {
      SharedPreferences.setMockInitialValues({});
      final repo = await EditionRepository.open();
      ProviderContainer open() => ProviderContainer(
        overrides: [editionRepositoryProvider.overrideWithValue(repo)],
      );
      final scope = open();
      addTearDown(scope.dispose);
      final vm = scope.read(editionProvider.notifier);
      final clip = a.story.clip(1);
      vm.bookmark(clip.key);
      vm.rate(clip, true, reviewDay: DateTime(2026, 12, 31, 18));
      await Future<void>.delayed(Duration.zero);
      final fresh = open();
      addTearDown(fresh.dispose);
      final stored = fresh.read(editionProvider);
      expect(savedHits([a, b], stored).single.index, 1);
      expect(stored.due(clip.key, DateTime(2026, 12, 31, 23, 59)), false);
      expect(stored.due(clip.key, DateTime(2027, 1, 1)), true);
      vm.bookmark(clip.key);
      expect(scope.read(editionProvider).reviewAfter, isEmpty);
    },
  );
  test('Leaving audio clears active queue, reopen resumes at the saved line and advances', () async {
    SharedPreferences.setMockInitialValues({});
    final engine = FakeAudioEngine({
      for (final item in [a, b])
        for (int i = 0; i < 3; i++) item.story.clip(i).uri: 3000,
    });
    addTearDown(engine.dispose);
    final scope = ProviderContainer(
      overrides: [
        editionRepositoryProvider.overrideWithValue(
          await EditionRepository.open(),
        ),
        audioEngineProvider.overrideWithValue(engine),
      ],
    );
    addTearDown(scope.dispose);
    final vm = scope.read(practiceProvider.notifier);
    vm.open(a.story, index: 1);
    await Future<void>.delayed(Duration.zero);
    vm.resetPreview();
    expect(scope.read(practiceProvider).queue, isEmpty);
    vm.open(b.story);
    await Future<void>.delayed(Duration.zero);
    vm.resetPreview();
    vm.open(a.story, continuous: true);
    await Future<void>.delayed(Duration.zero);
    expect(scope.read(practiceProvider).at, 1);
    engine.advanceTo(3000);
    await Future<void>.delayed(Duration.zero);
    expect(scope.read(practiceProvider).current.key, a.story.clip(2).key);
  });
}
