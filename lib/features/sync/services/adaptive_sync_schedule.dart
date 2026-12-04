/// Bounded polling intervals for due local work and remote reconciliation.
/// `jitter` is injectable so policy tests do not depend on random timing.
abstract final class AdaptiveSyncSchedule {
  static Duration queueDelay({
    required int idlePolls,
    required bool hasPendingWork,
    double jitter = 1,
  }) {
    if (hasPendingWork) return const Duration(seconds: 5);
    final exponent = idlePolls.clamp(0, 5);
    final seconds = (15 * (1 << exponent)).clamp(15, 300);
    final milliseconds = (seconds * 1000 * _bounded(jitter))
        .round()
        .clamp(1, 300000)
        .toInt();
    return Duration(milliseconds: milliseconds);
  }

  static Duration catalogInterval({required int idlePolls, double jitter = 1}) {
    final exponent = (idlePolls ~/ 3).clamp(0, 3);
    final minutes = (2 * (1 << exponent)).clamp(2, 15);
    final milliseconds = (minutes * 60000 * _bounded(jitter))
        .round()
        .clamp(1, 900000)
        .toInt();
    return Duration(milliseconds: milliseconds);
  }

  static double _bounded(double jitter) => jitter.clamp(0.75, 1.25);
}
