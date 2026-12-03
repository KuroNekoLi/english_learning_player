import 'package:material_ui/material_ui.dart';

/// Keeps foreground sync feedback visible after leaving the account screen.
final class SyncActivityBanner extends StatelessWidget {
  const SyncActivityBanner({
    super.key,
    required this.syncing,
    required this.downloading,
    this.phaseLabel,
  });

  final bool syncing;
  final bool downloading;
  final String? phaseLabel;

  @override
  Widget build(BuildContext context) {
    if (!syncing && !downloading) return const SizedBox.shrink();
    final message = syncing
        ? (phaseLabel == null ? '教材同步中…' : '$phaseLabel…')
        : '教材下載中…';
    return Semantics(
      liveRegion: true,
      label: message,
      child: Material(
        color: Theme.of(context).colorScheme.secondaryContainer,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const LinearProgressIndicator(),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
              child: Row(
                children: [
                  const Icon(Icons.sync, size: 18),
                  const SizedBox(width: 8),
                  Text(message),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
