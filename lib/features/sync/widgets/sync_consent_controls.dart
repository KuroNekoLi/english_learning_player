import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../sync_preference.dart';

final class SyncConsentControls extends ConsumerWidget {
  const SyncConsentControls({
    super.key,
    required this.preferenceKey,
    required this.busy,
    required this.onSync,
    this.readOnly = false,
  });

  final SyncPreferenceKey preferenceKey;
  final bool busy;
  final Future<void> Function() onSync;
  final bool readOnly;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final provider = syncPreferenceProvider(preferenceKey);
    final preference = ref.watch(provider);
    final choice = preference.asData?.value;
    final choose = ref.read(provider.notifier).choose;
    if (preference.isLoading) return const LinearProgressIndicator();
    if (preference.hasError) {
      return ListTile(
        title: const Text('無法讀取或儲存同步設定。'),
        trailing: TextButton(
          onPressed: () => ref.invalidate(provider),
          child: const Text('重試'),
        ),
      );
    }
    if (choice == SyncPreference.undecided) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('開啟教材同步？', style: Theme.of(context).textTheme.titleLarge),
          Text(
            readOnly ? '開啟後會讀取此 Google 帳號的教材清單、字幕與續播進度。點擊教材可串流，也可自行下載供離線播放。' : '開啟後會將本機匯入的音檔與字幕上傳至 Firebase。其他裝置會同步教材清單、字幕與續播進度，可串流播放或自行下載音檔。',
          ),
          Wrap(
            spacing: 12,
            children: [
              FilledButton(
                onPressed: busy ? null : () => choose(SyncPreference.enabled),
                child: const Text('開啟同步'),
              ),
              TextButton(
                onPressed: busy ? null : () => choose(SyncPreference.disabled),
                child: const Text('稍後'),
              ),
            ],
          ),
        ],
      );
    }
    final enabled = choice == SyncPreference.enabled;
    return Column(
      children: [
        SwitchListTile(
          title: const Text('自動同步教材與續播進度'),
          value: enabled,
          onChanged: (on) =>
              choose(on ? SyncPreference.enabled : SyncPreference.disabled),
        ),
        FilledButton(
          onPressed: busy || !enabled ? null : onSync,
          child: const Text('立即同步'),
        ),
      ],
    );
  }
}
