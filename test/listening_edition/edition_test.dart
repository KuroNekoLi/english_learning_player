import 'package:english_learning_player/core/audio/audio_engine.dart';
import 'package:english_learning_player/core/audio/audio_engine_provider.dart';
import 'package:english_learning_player/features/listening_edition/domain/edition.dart';
import 'package:english_learning_player/features/listening_edition/data/edition_repository.dart';
import 'package:english_learning_player/features/listening_edition/providers/edition_view_model.dart';
import 'package:english_learning_player/features/listening_edition/providers/practice_view_model.dart';
import 'package:english_learning_player/features/listening_edition/domain/envelopes.dart';
import 'package:english_learning_player/core/design_system/editorial_theme.dart';
import 'package:english_learning_player/features/listening_edition/presentation/practice/journal_page.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../fakes/fake_audio_engine.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late FakeAudioEngine engine;
  late ProviderContainer scope;
  late PracticeViewModel vm;
  late EditionViewModel journal;
  late EditionRepository repo;
  ProviderContainer create() => ProviderContainer(
    overrides: [
      audioEngineProvider.overrideWithValue(engine),
      editionRepositoryProvider.overrideWithValue(repo),
    ],
  );
  Future<void> settle() => Future<void>.delayed(Duration.zero);
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    repo = await EditionRepository.open();
    engine = FakeAudioEngine({for (final clip in allClips) clip.uri: 3000});
    scope = create();
    vm = scope.read(practiceProvider.notifier);
    journal = scope.read(editionProvider.notifier);
  });
  tearDown(() async {
    scope.dispose();
    await engine.dispose();
  });
  test(
    'Every sample has a real highlight, waveform and a unique quiz answer',
    () {
      expect(allClips.length, 17);
      for (final clip in allClips) {
        expect(clip.line.english, contains(clip.line.phrase));
        expect(envelopes[clip.key], hasLength(88));
      }
      for (final story in stories) {
        final q = story.quiz;
        final text = story.lines[q.cue].english;
        expect(q.options.where(text.contains), [q.options[q.answer]]);
      }
    },
  );
  test('A new cue conceals the text, saved review does not move the story checkpoint', () async {
    vm.open(stories.first);
    await settle();
    expect(engine.snapshot.playing, isTrue);
    vm.reveal();
    vm.reveal();
    expect(scope.read(practiceProvider).reveal, Reveal.bilingual);
    vm.next();
    await settle();
    expect(scope.read(practiceProvider).reveal, Reveal.blind);
    final clip = stories.first.clip(3);
    journal.bookmark(clip.key);
    vm.review([clip]);
    await settle();
    vm.rate(true);
    await settle();
    expect(scope.read(practiceProvider).exercise, Exercise.finished);
    final restored = create();
    addTearDown(restored.dispose);
    final persisted = restored.read(editionProvider);
    expect(persisted.start(stories.first), 1);
    expect(persisted.sentences.single.key, clip.key);
    expect(persisted.pending, isEmpty);
    expect(persisted.done, isEmpty);
  });
  test('Only the latest selection plays. Completion advances once, loop stays put and close stops', () async {
    vm.open(stories.first);
    vm.go(2);
    vm.go(1);
    await settle();
    expect(engine.snapshot.materialId, startsWith('story-0-1.'));
    expect(engine.playCalls, 1);
    vm.continuous();
    engine.advanceTo(3000);
    await settle();
    expect(scope.read(practiceProvider).at, 2);
    expect(scope.read(practiceProvider).reveal, Reveal.bilingual);
    vm.loop();
    engine.advanceTo(3000);
    await settle();
    expect(scope.read(practiceProvider).at, 2);
    expect(engine.snapshot.positionMs, 0);
    expect(engine.playCalls, 3);
    vm.close();
    await settle();
    expect(engine.snapshot.materialId, isNull);
    expect(engine.snapshot.playing, isFalse);
  });
  test(
    'Retry after failure, wrong answer replays, finish clears checkpoint',
    () async {
      vm.open(stories.first, index: 4);
      await settle();
      engine.fail(AudioFailure.sourceUnavailable);
      await settle();
      expect(scope.read(practiceProvider).error, isTrue);
      vm.toggle();
      await settle();
      expect(scope.read(practiceProvider).error, isFalse);
      vm.next();
      await settle();
      expect(scope.read(practiceProvider).exercise, Exercise.quiz);
      final before = engine.playCalls;
      vm.answer(0);
      await settle();
      expect(engine.playCalls, before + 1);
      vm.answer(1);
      expect(scope.read(practiceProvider).solved, isTrue);
      vm.finish();
      await settle();
      expect(scope.read(editionProvider).done, contains(stories.first.key));
      expect(scope.read(editionProvider).progress, isEmpty);
    },
  );
  for (final width in [320.0, 390.0, 860.0, 1360.0]) {
    testWidgets('Home and intensive view at width $width', (tester) async {
      tester.view.physicalSize = Size(width, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      if (width == 320) {
        tester.platformDispatcher.textScaleFactorTestValue = 1.6;
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      }
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: scope,
          child: MaterialApp(
            theme: EditorialTheme.light,
            home: const JournalPage(),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      final start = find.text('開始精聽');
      await tester.ensureVisible(start);
      await tester.tap(start);
      await tester.pumpAndSettle();
      expect(find.text('先聽聽看'), findsOneWidget);
      expect(find.text(stories.first.lines.first.english), findsNothing);
      vm.reveal();
      vm.reveal();
      await tester.pumpAndSettle();
      expect(find.text(stories.first.lines.first.chinese), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }
}
