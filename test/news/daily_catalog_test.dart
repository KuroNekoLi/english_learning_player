import 'package:english_learning_player/features/library/domain/material_repository.dart';
import 'package:english_learning_player/features/listening_edition/domain/daily_catalog.dart';
import 'package:english_learning_player/features/listening_edition/domain/news_catalog.dart';
import 'package:flutter_test/flutter_test.dart';

import '../features/library/cloud_material_retrieval_test.dart' show item;
import 'issue_test.dart' show example;

void main() {
  final current = DateTime.utc(2026, 12, 18, 16, 1);
  final earlier = current.subtract(const Duration(minutes: 2));
  final news = Article.parse({
    ...example(550),
    'issuedAt': current.toIso8601String(),
    'materialId': 'one',
    'editionId': '0123456789abcdef1234',
    'audioSha256': 'media',
  });
  test(
    'Taipei rollover; an unprepared back issue opens the catalog player',
    () {
      final rows = dailyCatalog([], [
        item('previous', earlier),
        item('other owner', current, owner: 'elsewhere'),
        item('personal', current, platform: false),
        item('local', current, status: MaterialStatus.localReady),
        item('expired', current, status: MaterialStatus.archived),
        item('one', current),
        item('Podcast', current),
      ], 'owner');
      expect(rows, hasLength(3));
      final latest = IssueSelection(rows, null);
      expect(latest.lead!.material!.id, 'one');
      expect(latest.lead!.hasChallenge, isFalse);
      expect(latest.lead!.material!.hasOfflineAudio, isFalse);
      expect(latest.days.map((d) => d.day), [19, 18]);
      final archive = IssueSelection(rows, latest.days.last);
      expect(archive.lead!.title, 'previous');
      expect(archive.remaining, isEmpty);
      expect(archive.archive, isTrue);
      expect(IssueSelection(rows, DateTime(1980)).archive, isFalse);
    },
  );
  test('One integrated record keeps regular playback and stays featured when a brief arrives', () {
    final original = item('one', earlier);
    final rows = dailyCatalog(
      [news, news],
      [original, item('late', current.add(const Duration(hours: 1)))],
      'owner',
    );
    final latest = IssueSelection(rows, null);
    expect(rows, hasLength(2));
    expect(latest.lead!.article, news);
    expect(latest.lead!.material, same(original));
    expect(latest.remaining.single.title, 'late');
    expect(latest.practice, [news]);
    expect(latest.days.single.day, 19);
  });
  test('Do not attach a quiz to a new recording with an old id', () {
    final replaced = LearningMaterial(
      id: 'one',
      title: 'new audio',
      createdAt: current,
      ownerId: 'owner',
      audioAssetId: 'audio',
      status: MaterialStatus.cloudReady,
      isPlatform: true,
      publishedAt: current,
      audioSha256: 'different',
    );
    final row = dailyCatalog([news], [replaced], 'owner').single;
    expect(row.article, isNull);
    expect(row.title, 'new audio');
  });
  test('verified reading-only issue remains in the shared front page', () {
    final data = example(551)
      ..remove('feature')
      ..addAll({
        'name': 'Verified excerpt',
        'issuedAt': current.toIso8601String(),
        'editionId': '0123456789abcdef1234',
        'materialId': 'reading',
      });
    final article = Article.parse(data);
    final rows = dailyCatalog([article], [], 'owner');
    expect(article.imported, isFalse);
    expect(article.playable, isTrue);
    expect(rows.single.hasChallenge, isFalse);
    expect(IssueSelection(rows, null).lead!.title, 'Verified excerpt');
    expect(article.story.clip(0).uri.path, endsWith('/551-0.wav'));
  });

  test('Revision is confined to the app media folder', () {
    expect(
      news.story.clip(0).uri.path,
      endsWith('/edition/0123456789abcdef1234/550-0.wav'),
    );
    expect(
      () => Article.parse({
        ...example(550),
        'issuedAt': current.toIso8601String(),
        'editionId': '../escape',
      }),
      throwsFormatException,
    );
  });
}
