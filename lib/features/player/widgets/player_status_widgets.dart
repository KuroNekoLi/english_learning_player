import 'package:material_ui/material_ui.dart';

import '../../../core/design_system/editorial_tokens.dart';
import '../player_view_state.dart';

/// Localized, truthful loading copy; no synthetic download percentage.
final class PlayerSubtitlePreparationPanel extends StatelessWidget {
  const PlayerSubtitlePreparationPanel({
    super.key,
    required this.phase,
    this.onRetry,
    required this.audioReady,
  });

  final SubtitleLoadPhase phase;
  final bool audioReady;
  final VoidCallback? onRetry;

  @override
  Widget build(BuildContext context) {
    final colors = EditorialColors.of(context);
    final theme = Theme.of(context);
    final failed = phase == SubtitleLoadPhase.failed;
    final title = switch (phase) {
      SubtitleLoadPhase.readingLocal => '正在讀取字幕…',
      SubtitleLoadPhase.checkingCloud => '正在確認雲端字幕…',
      SubtitleLoadPhase.downloading => '字幕檔下載中，請稍候…',
      SubtitleLoadPhase.failed => '字幕載入失敗',
      _ => '正在準備雙語字幕…',
    };
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(24),
        child: Semantics(
          liveRegion: true,
          child: Column(
            key: const ValueKey('subtitlePreparationPanel'),
            mainAxisSize: MainAxisSize.min,
            children: [
              DecoratedBox(
                decoration: BoxDecoration(
                  color: colors.activeSubtitle,
                  borderRadius: BorderRadius.circular(20),
                ),
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Icon(
                    failed
                        ? Icons.cloud_off_outlined
                        : Icons.closed_caption_outlined,
                    size: 28,
                    color: colors.primary,
                  ),
                ),
              ),
              const SizedBox(height: 16),
              Text(
                title,
                textAlign: TextAlign.center,
                style: theme.textTheme.titleMedium,
              ),
              const SizedBox(height: 8),
              Text(
                failed
                    ? '可重新載入字幕，音訊不受影響。'
                    : audioReady
                    ? '音訊已就緒，字幕完成後將自動顯示。'
                    : '音訊與學習教材將逐步就緒。',
                textAlign: TextAlign.center,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: colors.textSecondary,
                ),
              ),
              const SizedBox(height: 16),
              if (failed)
                OutlinedButton.icon(
                  onPressed: onRetry,
                  icon: const Icon(Icons.refresh),
                  label: const Text('重試字幕'),
                )
              else
                SizedBox(
                  width: 112,
                  child: LinearProgressIndicator(
                    minHeight: 3,
                    borderRadius: BorderRadius.circular(4),
                    semanticsLabel: title,
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

final class PlayerWorkspaceStatusStrip extends StatelessWidget {
  const PlayerWorkspaceStatusStrip({
    super.key,
    required this.label,
    this.loading = true,
    this.error = false,
    this.onRetry,
  });

  final String label;
  final bool loading;
  final bool error;
  final VoidCallback? onRetry;

  @override
  Widget build(BuildContext context) {
    final colors = EditorialColors.of(context);
    return Semantics(
      liveRegion: true,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            if (loading)
              SizedBox.square(
                dimension: 12,
                child: CircularProgressIndicator(
                  strokeWidth: 1.5,
                  color: colors.primary,
                ),
              )
            else
              Icon(
                error ? Icons.error_outline : Icons.info_outline,
                size: 14,
                color: error
                    ? Theme.of(context).colorScheme.error
                    : colors.textSecondary,
              ),
            const SizedBox(width: 8),
            Flexible(
              child: Text(
                label,
                style: Theme.of(context).textTheme.bodySmall?.copyWith(
                  color: error
                      ? Theme.of(context).colorScheme.error
                      : colors.textSecondary,
                ),
                textAlign: TextAlign.center,
              ),
            ),
            if (onRetry != null)
              TextButton(onPressed: onRetry, child: const Text('重試')),
          ],
        ),
      ),
    );
  }
}
