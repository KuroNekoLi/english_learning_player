import '../material_repository.dart';
import 'publication_filter.dart';

enum CloudMaterialPeriod { today, yesterday, threeDays, sevenDays, custom }

// IDs match the Coordinator registry; no Coordinator connection is needed.
const bbcNewsChannelId = 'UC16niRr50-MSBwiO3YDb3RA';
const knownNewsChannels = <String, String>{
  bbcNewsChannelId: 'BBC News',
  'UCIALMKvObZNtJ6AmdCLP7Lg': 'Bloomberg',
  'UCK7tptUDHh-RYDsdxO1-5QQ': 'WSJ',
  'UCupvZG-5ko_eiXAupbDfxWw': 'CNN',
};

DateTime taipeiCalendarDay(DateTime instant) {
  final local = instant.toUtc().add(const Duration(hours: 8));
  return DateTime.utc(local.year, local.month, local.day);
}

/// Dates represent Taipei calendar dates, encoded as UTC midnight labels.
final class CloudMaterialCriteria {
  CloudMaterialCriteria({
    required Set<String> channelIds,
    required this.startDay,
    required this.endDay,
  }) : channelIds = Set.unmodifiable(channelIds) {
    if (startDay.isAfter(endDay)) throw ArgumentError('Invalid date range');
  }
  final Set<String> channelIds;
  final DateTime startDay, endDay;
  // Stable family keys prevent repeat verification on unrelated UI rebuilds.
  @override
  bool operator ==(Object other) =>
      other is CloudMaterialCriteria &&
      startDay == other.startDay &&
      endDay == other.endDay &&
      channelIds.length == other.channelIds.length &&
      channelIds.containsAll(other.channelIds);

  @override
  int get hashCode =>
      Object.hash(startDay, endDay, Object.hashAllUnordered(channelIds));

  static CloudMaterialCriteria relative(
    Set<String> channels,
    CloudMaterialPeriod period,
    DateTime now,
  ) {
    final today = taipeiCalendarDay(now);
    final offset = switch (period) {
      CloudMaterialPeriod.today => 0,
      CloudMaterialPeriod.yesterday => 1,
      CloudMaterialPeriod.threeDays => 2,
      CloudMaterialPeriod.sevenDays => 6,
      CloudMaterialPeriod.custom => throw ArgumentError(
        'Custom dates required',
      ),
    };
    final start = today.subtract(Duration(days: offset));
    return CloudMaterialCriteria(
      channelIds: channels,
      startDay: start,
      endDay: period == CloudMaterialPeriod.yesterday ? start : today,
    );
  }

  List<LearningMaterial> apply(
    Iterable<LearningMaterial> materials,
    String owner,
  ) {
    final unique = <String, LearningMaterial>{
      for (final m in materials)
        if (m.isPlatform &&
            m.ownerId == owner &&
            m.status == MaterialStatus.cloudReady &&
            m.sourceChannelId != null &&
            channelIds.contains(m.sourceChannelId))
          m.id: m,
    };
    return PublicationFilter(
      start: startDay.subtract(const Duration(hours: 8)),
      endExclusive: endDay.add(const Duration(hours: 16)),
      sort: PublicationSort.newest,
    ).apply(unique.values, endDay);
  }
}

Map<String, String> cloudMaterialSources(
  Iterable<LearningMaterial> items,
  String owner,
) {
  final sources = <String, String>{...knownNewsChannels};
  for (final m in items) {
    final id = m.sourceChannelId;
    if (m.isPlatform &&
        m.ownerId == owner &&
        m.status == MaterialStatus.cloudReady &&
        id != null) {
      sources.putIfAbsent(id, () => m.sourceChannelName ?? id);
    }
  }
  return Map.unmodifiable(sources);
}
