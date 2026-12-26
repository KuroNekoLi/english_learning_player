import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../core/db/account_database_providers.dart';
import '../features/digest/digest_preference_provider.dart';
import '../features/entitlements/entitlement_provider.dart';
import '../features/library/library_view_model.dart';
import '../features/listening_edition/edition_widgets.dart';
import '../features/listening_edition/edition_view_model.dart';
import 'legal_pages.dart';
import 'shell_routes.dart';

class MyWorkspace extends ConsumerWidget {
  const MyWorkspace({super.key, required this.select, required this.signedIn});
  final ValueChanged<int> select;
  final bool signedIn;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final scope = ref.watch(accountScopeProvider);
    final items = ref.watch(libraryViewModelProvider).asData?.value;
    final downloaded = items
        ?.where(
          (m) =>
              m.ownerId == scope.ownerId && !m.isPlatform && m.hasOfflineAudio,
        )
        .length;
    final journal = ref.watch(editionProvider);
    final entitlement = ref.watch(userEntitlementProvider).asData?.value;
    final digest = ref.watch(digestPreferenceProvider).asData?.value;
    final due = journal.saved
        .where(
          (key) =>
              RegExp(r'^story-[-]?\d+-.+').hasMatch(key) &&
              journal.due(key, DateTime.now()),
        )
        .length;
    final paceLabel = switch (journal.paceGoal) {
      'easy' => '輕鬆入門',
      'challenge' => '原速挑戰',
      _ => '日常新聞',
    };
    final entries = [
      (ShellTab.library, Icons.library_books_outlined, '我的教材', '本機檔案、資料夾與播放紀錄'),
      (
        ShellTab.importSrt,
        Icons.subtitles_outlined,
        '匯入雙語字幕',
        '用自己的 SRT 逐句閱讀、填空與查句',
      ),
      (
        ShellTab.cloudCatalog,
        Icons.cloud_outlined,
        '共用雲端教材',
        '按頻道和日期找教材，管理離線下載',
      ),
      (
        ShellTab.account,
        Icons.tune_rounded,
        '帳號與設定',
        signedIn ? '同步、裝置和外觀' : '登入、同步和外觀',
      ),
    ];
    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(20, 32, 20, 60),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 940),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const Overline('MY ELP'),
              const SizedBox(height: 12),
              Text('我的', style: context.serif(42)),
              if (entitlement != null) ...[
                const SizedBox(height: 10),
                Align(
                  alignment: Alignment.centerLeft,
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 4,
                    ),
                    decoration: BoxDecoration(
                      border: Border.all(color: context.ink.primary),
                    ),
                    child: Text(
                      '方案：${entitlement.label}',
                      style: context.meta.copyWith(
                        color: context.ink.primary,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                ),
              ],
              const SizedBox(height: 18),
              Wrap(
                alignment: WrapAlignment.spaceBetween,
                crossAxisAlignment: WrapCrossAlignment.center,
                spacing: 12,
                runSpacing: 8,
                children: [
                  Text(
                    [
                      if (downloaded != null) '本機音訊 $downloaded 份',
                      '通勤 $paceLabel · ${journal.dailyMinutesGoal} 分鐘',
                      '完成挑戰 ${journal.done.length} 篇',
                    ].join('　 /　 '),
                    style: context.meta.copyWith(fontSize: 15),
                  ),
                  Wrap(
                    spacing: 8,
                    children: [
                      if (signedIn)
                        TextButton(
                          onPressed: () {
                            ref
                                .read(editionProvider.notifier)
                                .reopenOnboarding();
                            select(ShellTab.today);
                          },
                          child: const Text('調整通勤偏好'),
                        ),
                      TextButton.icon(
                        onPressed: () => select(ShellTab.review),
                        icon: const Icon(Icons.replay),
                        label: Text(due == 0 ? '複習中心' : '複習 $due 句'),
                      ),
                    ],
                  ),
                ],
              ),
              const SizedBox(height: 16),
              for (final (index, icon, title, detail) in entries) ...[
                Divider(height: 1, color: context.ink.divider),
                ListTile(
                  contentPadding: const EdgeInsets.symmetric(
                    horizontal: 2,
                    vertical: 12,
                  ),
                  leading: Icon(icon, color: context.ink.primary),
                  title: Text(title, style: context.serif(22)),
                  subtitle: Padding(
                    padding: const EdgeInsets.only(top: 6),
                    child: Text(detail, style: context.meta),
                  ),
                  trailing: const Icon(Icons.arrow_forward_rounded, size: 20),
                  onTap: () => select(index),
                ),
              ],
              if (signedIn && digest != null) ...[
                Divider(height: 1, color: context.ink.divider),
                SwitchListTile(
                  contentPadding: const EdgeInsets.symmetric(
                    horizontal: 2,
                    vertical: 8,
                  ),
                  secondary: Icon(
                    Icons.mail_outline_rounded,
                    color: context.ink.primary,
                  ),
                  title: Text('每日 5 分鐘通勤電子報', style: context.serif(20)),
                  subtitle: Text(
                    '每天上午 ${digest.hourTaipei}:00 寄出今日精選與第一句連結（預設關閉）',
                    style: context.meta,
                  ),
                  value: digest.enabled,
                  onChanged: (value) => ref
                      .read(digestPreferenceProvider.notifier)
                      .setEnabled(value),
                ),
              ],
              Divider(height: 1, color: context.ink.divider),
              const SizedBox(height: 16),
              Wrap(
                spacing: 16,
                runSpacing: 6,
                children: [
                  TextButton(
                    onPressed: () => Navigator.of(context).push(
                      MaterialPageRoute<void>(
                        builder: (_) => const PrivacyPolicyPage(),
                      ),
                    ),
                    child: const Text('隱私權政策'),
                  ),
                  TextButton(
                    onPressed: () => Navigator.of(context).push(
                      MaterialPageRoute<void>(
                        builder: (_) => const TermsOfServicePage(),
                      ),
                    ),
                    child: const Text('服務條款'),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}
