import 'dart:convert';

import 'package:english_learning_player/core/audio/audio_engine.dart';
import 'package:english_learning_player/core/audio/audio_engine_provider.dart';
import 'package:english_learning_player/features/listening_edition/edition_repository.dart';
import 'package:english_learning_player/features/listening_edition/news/library_reading.dart';
import 'package:english_learning_player/features/listening_edition/news/news_catalog.dart';
import 'package:english_learning_player/features/listening_edition/news/news_repository.dart';
import 'package:english_learning_player/features/listening_edition/practice_view_model.dart';
import 'package:english_learning_player/features/subtitles/domain/subtitle_models.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../fakes/fake_audio_engine.dart';
import '../features/library/cloud_material_retrieval_test.dart' show item;

SubtitleTrack track(
  String lang,
  String text, {
  String owner = 'owner',
  int offset = 0,
  bool selected = true,
}) => SubtitleTrack(
  id: lang,
  ownerId: owner,
  materialId: 'Garden',
  languageTag: lang,
  sourceName: 'Garden.srt',
  originalBytes: const [],
  revision: 1,
  offsetMs: offset,
  selectionMode: SubtitleSelectionMode.automatic,
  isSelected: selected,
  cues: [
    SubtitleCue(
      id: 'cue-$lang',
      sequence: 1,
      startMs: 0,
      endMs: 3000,
      text: text,
    ),
  ],
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final material = item('Garden', null, cached: true);
  final en = track('en', 'Check the garden.', offset: 250);
  final zh = track('zh-TW', '看看花園。');

  test(
    'offline selection excludes other accounts and remote-only recordings',
    () {
      expect(
        recentAudio([
          material,
          item('other', null, cached: true, owner: 'another'),
          item('remote', null),
        ], 'owner'),
        [material],
      );
    },
  );
  test(
    'the source cue, offset and translation survive projection into search',
    () {
      final reading = readingFrom(material, [en, zh])!;
      expect(reading.starts.single, 250);
      expect(reading.source!.cues.single, 'cue-en');
      expect(
        findLines([reading], '花園').single.clip.line.english,
        'Check the garden.',
      );
      expect(
        reading.story.clip(0).key,
        isNot(
          readingFrom(material, [
            track('en', 'New text.'),
            zh,
          ])!.story.clip(0).key,
        ),
      );
      expect(
        readingFrom(material, [en, track('zh', '錯誤', owner: 'other')]),
        isNull,
      );
      expect(
        readingFrom(material, [en, track('zh', '錯誤', offset: 5000)]),
        isNull,
      );
      expect(
        readingFrom(material, [en, track('zh', '錯誤', selected: false)]),
        isNull,
      );
    },
  );
  test('bundled edition works without worker and imports and journals stay profile-scoped', () async {
    final podcast = subtitleData(
      'Private show',
      '1\n00:00:00,000 --> 00:00:02,000\nCheck the garden.\n看看花園。\n',
    )..['podcast'] = true;
    SharedPreferences.setMockInitialValues({
      '${NewsRepository.storage}.owner': [jsonEncode(podcast)],
    });
    final owner = await NewsRepository.load('owner');
    final other = await NewsRepository.load('other');
    expect(owner.last.importedPodcast, isTrue);
    expect(other.any((a) => a.id == owner.last.id), isFalse);
    expect(other.where((a) => a.podcast), isNotEmpty);
    expect(other.where((a) => a.paired).length, 2);
    final store = await EditionRepository.open();
    await store.forProfile('owner').save({'key': 'private'});
    expect(store.forProfile('other').read(), isEmpty);
    expect(store.forProfile('owner').read()['key'], 'private');
  });
  test('dismissing a reading never unloads the library player', () async {
    final uri = Uri.parse('https://example.invalid/library.mp3');
    final engine = FakeAudioEngine({uri: 4000});
    final scope = ProviderContainer(
      overrides: [audioEngineProvider.overrideWithValue(engine)],
    );
    addTearDown(scope.dispose);
    addTearDown(engine.dispose);
    final practice = scope.read(practiceProvider.notifier);
    await engine.load(MediaSource(materialId: 'library', uri: uri));
    await engine.play();
    practice.resetPreview();
    await Future<void>.delayed(Duration.zero);
    expect(engine.snapshot.playing, isTrue);
    expect(engine.snapshot.materialId, 'library');
  });
}
