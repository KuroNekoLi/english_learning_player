import '../../../core/design_system/editorial_components.dart';

import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../../core/design_system/editorial_typography.dart';

import '../../../core/design_system/theme_mode_tile.dart';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../progress/domain/progress_models.dart';
import '../../sync/firebase_sync_dependencies.dart';
import '../../sync/firebase_sync_view_model.dart';
import '../../sync/sync_preference.dart';
import '../../sync/widgets/sync_consent_controls.dart';
import '../../sync/widgets/local_data_reset_tile.dart';
import '../../sync/widgets/sync_diagnostics_panel.dart';
import '../../sync/widgets/cloud_material_entry.dart';
import '../../sync/widgets/progress_conflict_dialog.dart';
import 'web_firebase_session_controller.dart';
import '../username_password_dialog.dart';
import '../link_read_only_username_dialog.dart';

final class WebAccountPage extends ConsumerWidget {
  const WebAccountPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final state = ref.watch(webFirebaseSessionProvider);
    final port = ref.watch(webFirebaseAuthPortProvider);
    final sync = ref.watch(firebaseSyncViewModelProvider);
    final viewModel = ref.read(firebaseSyncViewModelProvider.notifier);
    final endpoint = ref.watch(firebaseMediaEndpointProvider);
    final uid = state.uid;
    final key =
        uid != null && endpoint != null && endpoint.isMediaSyncConfigured
        ? (uid: uid, project: endpoint.project)
        : null;
    final consent =
        key != null &&
        ref.watch(syncPreferenceProvider(key)).asData?.value ==
            SyncPreference.enabled;
    final busy = state.busy || sync.busy;
    final syncBusy = busy || sync.isDownloading || sync.phase != null;
    return PopScope(
      canPop: true,
      child: Scaffold(
        appBar: AppBar(title: const EditorialMasthead('ACCOUNT', '帳號與同步')),
        body: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 440),
            child: ListView(
              padding: const EdgeInsets.all(24),
              children: [
                const ThemeModeTile(),
                ListTile(
                  leading: const Icon(Icons.info_outline),
                  title: const Text('開放原始碼授權'),
                  onTap: () => showLicensePage(
                    context: context,
                    applicationName: 'English Learning Player',
                  ),
                ),

                if (state.uid == null) ...[
                  Text(
                    'EDITORIAL READER',
                    style: Theme.of(context).textTheme.labelMedium?.copyWith(
                      color: Theme.of(context).colorScheme.primary,
                    ),
                  ),
                  const SizedBox(height: 12),
                  Text(
                    'A quieter way to learn.',
                    style: EditorialTypography.english(
                      context,
                      size: 36,
                      height: 1.2,
                    ),
                  ),
                  const Divider(),
                ],
                const SizedBox(height: 16),
                Text(
                  state.uid == null ? '登入同步帳號' : '已登入同步帳號',
                  style: Theme.of(context).textTheme.headlineSmall,
                ),
                const SizedBox(height: 12),
                Text(
                  state.uid == null
                      ? '使用 Google 登入後，可以同步這個帳號的教材。'
                      : '登出後會回到離線教材庫。',
                  textAlign: TextAlign.center,
                ),
                const SizedBox(height: 24),
                if (state.uid == null)
                  Column(
                    children: [
                      Semantics(
                        label: '使用 Google 登入',
                        button: true,
                        child: SizedBox(
                          width: 240,
                          height: 48,
                          child: OutlinedButton(
                            key: const ValueKey('webGoogleSignIn'),
                            onPressed: state.busy || !port.isConfigured
                                ? null
                                : () => unawaited(
                                    ref
                                        .read(
                                          webFirebaseSessionProvider.notifier,
                                        )
                                        .signInWithGoogle(),
                                  ),
                            child: Row(
                              mainAxisAlignment: MainAxisAlignment.center,
                              children: [
                                Image.asset(
                                  'assets/auth/google-sign-in.png',
                                  height: 40,
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(height: 12),
                      ExpansionTile(
                        tilePadding: EdgeInsets.zero,
                        title: Text(
                          '其他登入方式（唯讀帳號）',
                          style: Theme.of(context).textTheme.bodySmall,
                        ),
                        children: [
                          TextButton(
                            key: const ValueKey('webUsernamePasswordSignIn'),
                            onPressed: busy || !port.isConfigured
                                ? null
                                : () => unawaited(
                                    _signInWithUsername(context, ref),
                                  ),
                            child: const Text('使用帳號密碼登入（唯讀）'),
                          ),
                        ],
                      ),
                    ],
                  )
                else
                  Column(
                    children: [
                      if (state.readOnly)
                        const ListTile(
                          leading: Icon(Icons.visibility_outlined),
                          title: Text('帳號密碼登入：唯讀'),
                          subtitle: Text('可以讀取與下載教材；雲端不接受上傳、修改或刪除。'),
                        ),
                      if (state.canProvisionReadOnlyLogin)
                        TextButton(
                          key: const ValueKey('webProvisionReadOnlyUsername'),
                          onPressed: busy
                              ? null
                              : () => unawaited(
                                  _provisionReadOnlyUsername(context, ref),
                                ),
                          child: const Text('建立帳號密碼唯讀登入'),
                        ),
                      FilledButton.tonal(
                        key: const ValueKey('webSignOut'),
                        onPressed: busy
                            ? null
                            : () => unawaited(
                                ref
                                    .read(webFirebaseSessionProvider.notifier)
                                    .signOut(),
                              ),
                        child: const Text('登出'),
                      ),
                    ],
                  ),
                if (key != null) ...[
                  SyncConsentControls(
                    preferenceKey: key,
                    busy: syncBusy,
                    onSync: viewModel.sync,
                    readOnly: state.readOnly,
                  ),
                  if (consent)
                    SyncDiagnosticsPanel(state: sync, readOnly: state.readOnly)
                  else if (sync.status case final message?)
                    Semantics(liveRegion: true, child: Text(message)),
                  if (consent)
                    for (final material in sync.materials.where(
                      (item) =>
                          (sync.conflicts[item.materialId]?.isNotEmpty ??
                          false),
                    ))
                      CloudMaterialEntry(
                        material: material,
                        conflicts:
                            sync.conflicts[material.materialId] ?? const [],
                        onResolve: busy || state.readOnly
                            ? null
                            : (candidate) =>
                                  _resolve(context, viewModel, candidate),
                      ),
                ] else if (state.uid != null)
                  const Text('教材同步尚未設定。'),
                if (busy && sync.phase == null) ...[
                  const SizedBox(height: 16),
                  const LinearProgressIndicator(),
                ],
                if (state.message case final message?) ...[
                  const SizedBox(height: 16),
                  Semantics(
                    liveRegion: true,
                    child: Text(
                      message,
                      key: const ValueKey('webAuthMessage'),
                      textAlign: TextAlign.center,
                    ),
                  ),
                ] else if (state.uid == null && !port.isConfigured) ...[
                  const SizedBox(height: 16),
                  Text(
                    port.unavailableReason ?? 'Firebase Web Auth 尚未設定。',
                    textAlign: TextAlign.center,
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                ],
                if (uid != null)
                  LocalDataResetTile(
                    enabled: !syncBusy,
                    signOut: () =>
                        ref.read(webFirebaseSessionProvider.notifier).signOut(),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Future<void> _resolve(
    BuildContext context,
    FirebaseSyncViewModel viewModel,
    ProgressCandidate candidate,
  ) async {
    final choice = await showProgressConflictDialog(context, candidate);
    if (choice != null && context.mounted) {
      await viewModel.resolve(candidate, choice);
    }
  }

  Future<void> _signInWithUsername(BuildContext context, WidgetRef ref) async {
    final entered = await showDialog<({String username, String password})>(
      context: context,
      builder: (_) => const UsernamePasswordDialog(),
    );
    if (entered == null || !context.mounted) return;
    await ref
        .read(webFirebaseSessionProvider.notifier)
        .signInWithUsername(entered.username, entered.password);
  }

  Future<void> _provisionReadOnlyUsername(
    BuildContext context,
    WidgetRef ref,
  ) async {
    final entered = await showDialog<({String username, String password})>(
      context: context,
      builder: (_) => const LinkReadOnlyUsernameDialog(),
    );
    if (entered == null || !context.mounted) return;
    await ref
        .read(webFirebaseSessionProvider.notifier)
        .provisionReadOnlyLogin(entered.username, entered.password);
  }
}
