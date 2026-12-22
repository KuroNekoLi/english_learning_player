import 'package:material_ui/material_ui.dart';

import '../data/sync_diagnostics.dart';
import '../firebase_sync_view_model.dart';

final class SyncDiagnosticsPanel extends StatelessWidget {
  const SyncDiagnosticsPanel({
    super.key,
    required this.state,
    this.readOnly = false,
  });
  final FirebaseSyncViewState state;
  final bool readOnly;

  String _time(BuildContext context, DateTime value) {
    final local = value.toLocal();
    final format = MaterialLocalizations.of(context);
    return '${format.formatShortDate(local)} ${format.formatTimeOfDay(TimeOfDay.fromDateTime(local))}';
  }

  String _stateLabel(SyncQueueGroup group) => switch (group.state) {
    'queued' => group.errorCode == null ? '待送' : '等待重試',
    'leased' => '已領取（可能等待租約到期）',
    'waitingForAuth' => '等待登入',
    'needsAttention' => '需要處理',
    _ => '其他待處理',
  };

  @override
  Widget build(BuildContext context) {
    final phase = state.phase;
    final queue = state.queue;
    final theme = Theme.of(context);
    final processed = state.hydrated;
    final total = state.catalogTotal;
    return Column(
      key: const ValueKey('syncDiagnosticsPanel'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const Divider(),
        Text('同步狀態', style: theme.textTheme.titleMedium),
        const SizedBox(height: 8),
        Semantics(
          liveRegion: true,
          child: Text(phase == null ? '目前沒有執行同步' : '目前：${phase.label}'),
        ),
        if (phase == SyncPhase.hydration) ...[
          const SizedBox(height: 4),
          Text('已處理 $processed / $total 篇教材（不代表全部成功）'),
          if (total > 0)
            LinearProgressIndicator(
              value: (processed / total).clamp(0.0, 1.0).toDouble(),
            ),
        ] else if (phase != null)
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 8),
            child: LinearProgressIndicator(),
          ),
        if (state.status case final message?) ...[
          const SizedBox(height: 8),
          Text('最近同步結果：$message'),
        ],
        if (state.catalogRefreshIssue case final issue?) Text('教材同步：$issue'),
        if (state.diagnosticIssue != null)
          ExpansionTile(
            key: const PageStorageKey('syncLastIssue'),
            tilePadding: EdgeInsets.zero,
            title: const Text('最近同步診斷'),
            children: [
              Align(
                alignment: Alignment.centerLeft,
                child: Text(
                  state.diagnosticIssue!,
                  style: theme.textTheme.bodySmall,
                ),
              ),
            ],
          ),
        const SizedBox(height: 12),
        if (readOnly)
          const Text('唯讀帳號只接收雲端資料，不會送出本機操作。')
        else if (state.diagnosticsUnavailable)
          const Text('暫時無法讀取本機佇列；不影響同步。')
        else if (queue == null)
          const Text('尚未取得本機佇列狀態。')
        else ...[
          Text('本機未完成操作：${queue.pending} 筆', style: theme.textTheme.titleSmall),
          const SizedBox(height: 4),
          Text(
            '待送 ${queue.count('queued')} · 已領取 ${queue.count('leased')} · 待登入 ${queue.count('waitingForAuth')} · 需處理 ${queue.count('needsAttention')}',
          ),
          if (queue.count('needsAttention') > 0)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text(
                '有 ${queue.count('needsAttention')} 筆操作需要處理，可展開詳情查看原因。',
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: theme.colorScheme.error,
                ),
              ),
            )
          else if (queue.groups.any((g) => g.errorCode != null))
            const Padding(
              padding: EdgeInsets.only(top: 8),
              child: Text('有操作等待重試，原始資料仍保留在此裝置。'),
            ),
          ExpansionTile(
            key: const PageStorageKey('syncQueueDetails'),
            tilePadding: EdgeInsets.zero,
            childrenPadding: EdgeInsets.zero,
            title: const Text('各類操作與診斷詳情'),
            children: [
              Align(
                alignment: Alignment.centerLeft,
                child: Text(
                  '佇列快照：${_time(context, queue.observedAt)}',
                  style: theme.textTheme.bodySmall,
                ),
              ),
              if (queue.lastCompletedAt != null)
                Align(
                  alignment: Alignment.centerLeft,
                  child: Text(
                    '最近 Outbox 完成：${_time(context, queue.lastCompletedAt!)}',
                    style: theme.textTheme.bodySmall,
                  ),
                ),
              for (final group in queue.groups)
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  title: Text(
                    '${syncEntityLabel(group.kind)} · ${_stateLabel(group)}',
                  ),
                  trailing: Text('${group.count} 筆'),
                  subtitle: group.errorCode == null && group.attempts == 0
                      ? null
                      : Text(
                          [
                            if (group.errorCode != null)
                              '代碼：${group.errorCode}',
                            if (group.attempts > 0) '最多已嘗試 ${group.attempts} 次',
                            if (group.nextRetryAt != null)
                              '最早可重試：${_time(context, group.nextRetryAt!)}',
                          ].join('\n'),
                        ),
                ),
              if (queue.count('needsAttention') > 0)
                const Text('「立即同步」會重新安排已耗盡重試次數的暫時性播放進度錯誤；其他項目依原有重試規則處理。'),
              const Text('筆數為此裝置本機操作，含等待前置工作的項目；不等同教材數或雲端同步完成率。'),
            ],
          ),
        ],
        const Divider(),
      ],
    );
  }
}
