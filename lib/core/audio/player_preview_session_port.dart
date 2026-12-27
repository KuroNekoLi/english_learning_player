/// Opaque handle returned when suspending the active player session for a
/// short preview (such as a dictionary original-context clip).
abstract interface class PlayerSuspensionHandle {}

typedef SuspendPlayerCallback = Future<PlayerSuspensionHandle?> Function();
typedef ResumePlayerCallback = Future<void> Function(PlayerSuspensionHandle?);
