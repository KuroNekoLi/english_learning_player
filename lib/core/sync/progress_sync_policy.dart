/// Playback progress cadence shared by the recorder, session scheduler and
/// Firebase runtime.
final class ProgressSyncPolicy {
  const ProgressSyncPolicy._();

  static const localCheckpointInterval = Duration(seconds: 15);
  static const cloudCheckpointInterval = Duration(seconds: 120);
  static const prioritySeekDebounce = Duration(milliseconds: 300);

  static bool localCheckpointDue(
    DateTime? last,
    DateTime now, {
    Duration interval = localCheckpointInterval,
  }) => last == null || now.difference(last) >= interval;

  static bool cloudCheckpointDue(DateTime? last, DateTime now) =>
      last == null || now.difference(last) >= cloudCheckpointInterval;
}
