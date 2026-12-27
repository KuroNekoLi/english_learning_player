import 'package:material_ui/material_ui.dart';

import '../../../core/design_system/editorial_components.dart';
import '../../../core/design_system/editorial_tokens.dart';
import '../../../core/design_system/editorial_typography.dart';
import '../../../core/sync/sync_contracts.dart';
import '../domain/material_repository.dart';
import '../services/offline_material_verifier.dart';
import 'cloud_material_retrieval_components.dart';

final class CloudMaterialResultRow extends StatelessWidget {
  const CloudMaterialResultRow({
    super.key,
    required this.material,
    this.readiness,
    required this.progress,
    required this.queued,
    required this.positionMs,
    required this.selecting,
    required this.selected,
    required this.onToggle,
    required this.onPlay,
    required this.onDownload,
  });
  final LearningMaterial material;
  final OfflineMaterialReadiness? readiness;
  final CloudDownloadProgress? progress;
  final bool queued, selecting, selected;
  final int? positionMs;
  final VoidCallback? onToggle, onDownload;
  final VoidCallback onPlay;

  String get _status {
    if (progress != null) {
      return switch (progress!.phase) {
        CloudDownloadPhase.queued => '等待下載',
        CloudDownloadPhase.audio => '音訊下載中',
        CloudDownloadPhase.subtitles => '字幕與教材同步中',
        CloudDownloadPhase.failed =>
          progress!.audioCached ? '音訊已快取 · 教材同步失敗' : '下載失敗 · 可重試',
      };
    }
    if (queued) return '等待下載';
    if (material.cloudAudioUpdateAvailable) return '離線音訊有更新';
    if (material.hasOfflineAudio) {
      return switch (readiness) {
        OfflineMaterialReadiness.ready => '已完整下載',
        OfflineMaterialReadiness.incomplete => '離線資源待補齊',
        OfflineMaterialReadiness.unknown => '音訊已快取 · 教材完整度未確認',
        null => '音訊已快取 · 正在檢查教材',
      };
    }
    return '雲端可用';
  }

  IconData get _icon {
    if (progress?.phase == CloudDownloadPhase.failed) {
      return Icons.error_outline;
    }
    if (progress != null || queued) return Icons.downloading;
    if (material.cloudAudioUpdateAvailable) return Icons.update;
    if (readiness == OfflineMaterialReadiness.ready) {
      return Icons.check_circle_outline;
    }
    return material.hasOfflineAudio
        ? Icons.headphones_outlined
        : Icons.cloud_outlined;
  }

  String get _details {
    final duration = material.durationMs;
    final tracks = material.subtitleTracks;
    final en = tracks.any((t) => t.languageTag.toLowerCase().startsWith('en'));
    final zh = tracks.any((t) => t.languageTag.toLowerCase().startsWith('zh'));
    final cloud = material.cloudSubtitleLanguages;
    final cloudEn = cloud.any((tag) => tag.startsWith('en'));
    final cloudZh = cloud.any((tag) => tag.startsWith('zh'));
    return [
      if (duration != null && duration > 0) _duration(duration),
      if (en && zh)
        '雙語字幕'
      else if (cloudEn && cloudZh)
        '雲端雙語字幕'
      else if (cloud.isNotEmpty)
        '雲端字幕 ${cloud.length} 軌'
      else if (tracks.isNotEmpty)
        '字幕 ${tracks.length} 軌'
      else
        '字幕資訊待載入',
      if (material.hasCloudLearning) '雲端學習教材',
    ].join(' · ');
  }

  String _duration(int ms) {
    final seconds = ms ~/ 1000;
    return '${seconds ~/ 60}:${(seconds % 60).toString().padLeft(2, '0')}';
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final c = EditorialColors.of(context);
    final failed = progress?.phase == CloudDownloadPhase.failed;
    final date = material.publishedAt;
    final actions = Wrap(
      spacing: 4,
      children: [
        TextButton.icon(
          onPressed: onPlay,
          icon: const Icon(Icons.play_arrow, size: 20),
          label: Text((positionMs ?? 0) > 0 ? '繼續學習' : '開始學習'),
        ),
        if (onDownload != null)
          TextButton.icon(
            onPressed: onDownload,
            icon: const Icon(Icons.download, size: 20),
            label: Text(
              failed
                  ? '重試下載'
                  : material.hasOfflineAudio &&
                        !material.cloudAudioUpdateAvailable
                  ? '補齊教材'
                  : '離線下載',
            ),
          ),
      ],
    );
    return LayoutBuilder(
      builder: (context, box) {
        final wide =
            box.maxWidth >= 700 &&
            MediaQuery.textScalerOf(context).scale(14) <= 18.2;
        return EditorialListRow(
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 12),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                if (selecting)
                  Checkbox(
                    value: selected,
                    onChanged: onToggle == null ? null : (_) => onToggle!(),
                    semanticLabel: material.title,
                  ),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        '${material.sourceChannelName ?? material.sourceChannelId ?? "新聞"} · ${date == null ? "上傳日期不明" : (material.publishedAtPrecision == "estimated" ? "約 " : "") + cloudTimestamp(date)}',
                        style: t.bodySmall,
                      ),
                      const SizedBox(height: 4),
                      Text(
                        material.title,
                        style: EditorialTypography.english(
                          context,
                          size: 19,
                          height: 1.3,
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(_details, style: t.bodySmall),
                      const SizedBox(height: 6),
                      Wrap(
                        spacing: 8,
                        runSpacing: 4,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          Icon(
                            _icon,
                            size: 18,
                            color: failed ? c.error : c.primary,
                          ),
                          Text(
                            _status,
                            style: t.bodySmall?.copyWith(
                              color: failed ? c.error : c.textSecondary,
                            ),
                          ),
                          if ((positionMs ?? 0) > 0)
                            Text(
                              '上次播放 ${_duration(positionMs!)}',
                              style: t.bodySmall,
                            ),
                        ],
                      ),
                      if (progress != null && !failed)
                        Padding(
                          padding: const EdgeInsets.only(top: 8),
                          child: LinearProgressIndicator(
                            value: progress!.phase == CloudDownloadPhase.audio
                                ? progress!.fraction
                                : null,
                          ),
                        ),
                      if (!selecting && !wide) actions,
                    ],
                  ),
                ),
                if (wide && !selecting) ...[const SizedBox(width: 16), actions],
              ],
            ),
          ),
        );
      },
    );
  }
}
