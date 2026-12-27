import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../../core/account/account_scope_providers.dart';
import '../local_data_reset_controller.dart';

final class LocalDataResetTile extends ConsumerWidget {
  const LocalDataResetTile({
    super.key,
    required this.enabled,
    required this.signOut,
  });

  final bool enabled;
  final Future<void> Function() signOut;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final busy = ref.watch(localResetGateProvider);
    return ListTile(
      key: const ValueKey('resetLocalData'),
      leading: const Icon(Icons.delete_sweep_outlined),
      title: const Text('重置本機資料'),
      subtitle: const Text('清空本機教材、快取及同步紀錄，不刪除雲端資料'),
      enabled: enabled && !busy,
      onTap: !enabled || busy
          ? null
          : () async {
              final confirmed = await showDialog<bool>(
                context: context,
                builder: (context) => AlertDialog(
                  title: const Text('重置本機資料並登出？'),
                  content: Text(
                    '此操作會清除目前帳號在此裝置的本地資料庫、音檔副本、學習紀錄及所有待同步任務。'
                    '未上傳的本機資料將永久遺失。Firebase 雲端資料與原始匯入檔案不會被刪除。'
                    '完成後請重新登入並啟用同步。'
                    '${kIsWeb ? '\n\n請先關閉其他 ELP 瀏覽器分頁。' : ''}',
                  ),
                  actions: [
                    TextButton(
                      onPressed: () => Navigator.pop(context, false),
                      child: const Text('取消'),
                    ),
                    FilledButton(
                      onPressed: () => Navigator.pop(context, true),
                      child: const Text('重置並登出'),
                    ),
                  ],
                ),
              );
              if (confirmed != true || !context.mounted) return;
              await ref
                  .read(localDataResetControllerProvider.notifier)
                  .reset(signOut);
            },
    );
  }
}

/// Remains visible while the account-keyed MaterialApp switches to signed out.
final class LocalDataResetOverlay extends ConsumerWidget {
  const LocalDataResetOverlay({super.key, required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final busy = ref.watch(localResetGateProvider);
    final message = ref.watch(localDataResetControllerProvider);
    if (!busy && message == null) return child;
    return Stack(
      children: [
        child,
        const Positioned.fill(
          child: ModalBarrier(dismissible: false, color: Colors.black54),
        ),
        Center(
          child: AlertDialog(
            title: Text(busy ? '正在重置本機資料' : '本機資料重置'),
            content: busy
                ? const Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      LinearProgressIndicator(),
                      if (kIsWeb) ...[
                        SizedBox(height: 16),
                        Text('請關閉其他 ELP 瀏覽器分頁，完成後才可重新登入。'),
                      ],
                    ],
                  )
                : Text(message!),
            actions: [
              if (!busy)
                TextButton(
                  onPressed: ref
                      .read(localDataResetControllerProvider.notifier)
                      .dismiss,
                  child: const Text('確定'),
                ),
            ],
          ),
        ),
      ],
    );
  }
}
