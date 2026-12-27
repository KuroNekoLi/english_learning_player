import 'package:english_learning_player/features/library/domain/publication_filter.dart';
import 'package:english_learning_player/features/library/domain/material_repository.dart';
import 'package:flutter_test/flutter_test.dart';

LearningMaterial item(String id, DateTime? date, String? channel) =>
    LearningMaterial(
      id: id,
      ownerId: 'owner',
      title: id,
      audioAssetId: id,
      status: MaterialStatus.cloudReady,
      createdAt: DateTime.utc(2020),
      publishedAt: date,
      sourceChannelId: channel,
    );

void main() {
  final now = DateTime.utc(2026, 12, 8, 12);
  final items = [
    item('unknown', null, null),
    item('older', now.subtract(const Duration(days: 8)), 'bbc'),
    item('recent', now.subtract(const Duration(days: 1)), 'bbc'),
    item('other', now.subtract(const Duration(hours: 1)), 'cnn'),
    item('boundary', now.subtract(const Duration(days: 7)), 'bbc'),
  ];
  test(
    'rolling date and channel use publication dates, not creation dates',
    () {
      final filter = PublicationFilter(
        days: 7,
        channelId: 'bbc',
        sort: PublicationSort.newest,
      );
      expect(filter.apply(items, now).map((m) => m.id), ['recent', 'boundary']);
    },
  );
  test('custom end is exclusive and unknown dates sort last', () {
    final filter = PublicationFilter(
      start: DateTime.utc(2026, 12, 7),
      endExclusive: DateTime.utc(2026, 12, 8),
    );
    expect(filter.apply(items, now).map((m) => m.id), ['recent']);
    expect(
      const PublicationFilter(sort: PublicationSort.oldest)
          .apply(items, now)
          .last
          .id,
      'unknown',
    );
    expect(const PublicationFilter().apply(items, now), items);
  });
}
