/// Pure duration formatting helpers shared across library, history, and player UI.
String formatPlaybackDuration(
  int durationMs, {
  bool padHours = false,
}) {
  final seconds = durationMs ~/ 1000;
  final hours = seconds ~/ 3600;
  final minutes = (seconds % 3600) ~/ 60;
  final remainder = seconds % 60;
  final mm = minutes.toString().padLeft(2, '0');
  final ss = remainder.toString().padLeft(2, '0');
  if (hours > 0) {
    final hh = padHours ? hours.toString().padLeft(2, '0') : '$hours';
    return '$hh:$mm:$ss';
  }
  return '$mm:$ss';
}
