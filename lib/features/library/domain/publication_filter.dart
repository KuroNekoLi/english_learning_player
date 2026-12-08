import '../material_repository.dart';

enum PublicationSort { library, newest, oldest }

final class PublicationFilter {
  const PublicationFilter({
    this.days,
    this.start,
    this.endExclusive,
    this.channelId,
    this.sort = PublicationSort.library,
  });
  final int? days;
  final DateTime? start;
  final DateTime? endExclusive;
  final String? channelId;
  final PublicationSort sort;
  bool get active =>
      days != null ||
      start != null ||
      channelId != null ||
      sort != PublicationSort.library;

  List<LearningMaterial> apply(Iterable<LearningMaterial> items, DateTime now) {
    final lower = days == null ? start : now.subtract(Duration(days: days!));
    final upper = days == null ? endExclusive : now;
    final result = items.where((item) {
      if (channelId != null && item.sourceChannelId != channelId) return false;
      final date = item.publishedAt;
      if (lower != null && (date == null || date.isBefore(lower))) return false;
      if (upper != null &&
          (date == null ||
              (days == null ? !date.isBefore(upper) : date.isAfter(upper)))) {
        return false;
      }
      return true;
    }).toList();
    if (sort != PublicationSort.library) {
      result.sort((a, b) {
        final x = a.publishedAt, y = b.publishedAt;
        if (x == null || y == null) {
          if (x == null && y == null) return a.id.compareTo(b.id);
          return x == null ? 1 : -1;
        }
        final cmp = sort == PublicationSort.newest
            ? y.compareTo(x)
            : x.compareTo(y);
        return cmp == 0 ? a.id.compareTo(b.id) : cmp;
      });
    }
    return result;
  }
}
