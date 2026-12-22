import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../core/db/account_database_providers.dart';
import '../core/design_system/editorial_components.dart';

import '../features/dictionary/widgets/word_bank_page.dart';
import '../features/bookmarks/bookmarks_page.dart';
import '../features/library/library_view_model.dart';
import '../features/library/library_folder_view_model.dart';
import '../features/library/material_repository.dart';
import '../features/library/services/media_selection_import_service.dart';
import '../features/library/widgets/library_actions_menu.dart';
import '../features/library/widgets/library_item_actions.dart';
import '../features/library/widgets/library_material_list.dart';
import '../features/library/widgets/library_prewarm_binding.dart';
import '../features/library/widgets/library_subtitle_grouping_menu.dart';
import '../features/auth/web/web_account_page.dart';
import '../features/player/player_page.dart';
import '../features/player/widgets/playback_history_page.dart';
import '../features/player/widgets/recent_playback_mini_player.dart';
import '../features/sync/firebase_sync_view_model.dart';
import '../features/sync/widgets/sync_activity_banner.dart';
import 'library_folder_page.dart';
import 'cloud_material_retrieval_route.dart';
import '../features/library/widgets/cloud_material_retrieval_page.dart';

final class WebLibraryPage extends ConsumerStatefulWidget {
  const WebLibraryPage({super.key, this.embedded = false});
  final bool embedded;

  @override
  ConsumerState<WebLibraryPage> createState() => _WebLibraryPageState();
}

final class _WebLibraryPageState extends ConsumerState<WebLibraryPage> {
  bool _importing = false;
  bool _groupBySubtitles = false;
  List<MediaFileImportProgress> _importProgress = const [];

  Future<void> _importMedia() async {
    setState(() {
      _importing = true;
      _importProgress = const [];
    });
    try {
      final result = await ref.read(libraryImportProvider)(
        onProgress: (progress) {
          if (mounted) setState(() => _importProgress = progress);
        },
      );
      if (result == null || !mounted) return;
      final message =
          '音訊 ${result.importedMaterials.length} 個、'
          '字幕 ${result.subtitlesImported} 條；'
          '學習教材 ${result.learningImported}、未配對 ${result.unmatchedLearning}、失敗 ${result.learningFailures}；'
          '失敗 ${result.audioFailures + result.subtitleFailures}、'
          '未配對 SRT ${result.unmatchedSubtitles}、'
          '歧義 ${result.ambiguousSubtitles}。';
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(message)));
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(const SnackBar(content: Text('匯入失敗，請確認檔案格式與瀏覽器儲存空間。')));
      }
    } finally {
      if (mounted) {
        setState(() {
          _importing = false;
          _importProgress = const [];
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final account = ref.watch(accountScopeProvider);
    final prewarm = LibraryPrewarmBinding.watch(ref);
    final library = ref.watch(libraryViewModelProvider);
    final folders = ref.watch(libraryFoldersProvider);
    final assigned =
        ref.watch(libraryAssignedMaterialsProvider).value ?? const <String>{};
    final syncState = ref.watch(firebaseSyncViewModelProvider);
    final downloadProgress = syncState.downloadProgress.values.toList(
      growable: false,
    );
    final materials = (library.asData?.value ?? const <LearningMaterial>[])
        .where(
          (material) =>
              !material.isPlatform && material.ownerId == account.ownerId,
        )
        .toList(growable: false);
    return Scaffold(
      appBar: AppBar(
        title: const EditorialMasthead('LIBRARY', '教材庫'),
        actions: [
          if (!widget.embedded) const OpenWordBankButton(),
          IconButton(
            tooltip: '我的收藏',
            icon: const Icon(Icons.bookmark_border),
            onPressed: () => Navigator.of(context).push(
              MaterialPageRoute<void>(builder: (_) => const BookmarksPage()),
            ),
          ),
          IconButton(
            tooltip: '播放紀錄',
            icon: const Icon(Icons.history),
            onPressed: () => Navigator.of(context).push(
              MaterialPageRoute<void>(
                builder: (_) => const PlaybackHistoryPage(),
              ),
            ),
          ),
          LibrarySubtitleGroupingMenu(
            grouped: _groupBySubtitles,
            onChanged: (value) => setState(() => _groupBySubtitles = value),
          ),
          LibraryActionsMenu(onImportMedia: _importing ? null : _importMedia),
          if (!widget.embedded)
            IconButton(
              tooltip: '帳號與同步',
              onPressed: () => Navigator.of(context).push(
                MaterialPageRoute<void>(builder: (_) => const WebAccountPage()),
              ),
              icon: const Icon(Icons.account_circle_outlined),
            ),
        ],
      ),
      body: Column(
        children: [
          SyncActivityBanner(
            syncing: syncState.syncing,
            downloading: syncState.isDownloading,
            phaseLabel: syncState.phase?.label,
          ),
          Expanded(
            child: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 1000),
                child: LibraryMaterialList(
                  key: ValueKey(account.ownerId),
                  prewarmBinding: prewarm,
                  library: library,
                  heading: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      const EditorialPageHeading(
                        eyebrow: "LISTENING LIBRARY",
                        title: "我的教材",
                      ),
                      if (!widget.embedded)
                        CloudMaterialLibraryEntry(
                          onOpen: () =>
                              openCloudMaterialRetrieval(context, account),
                        ),
                    ],
                  ),
                  materials: materials
                      .where((item) => !assigned.contains(item.id))
                      .toList(),
                  gridMode: false,
                  groupBySubtitles: _groupBySubtitles,
                  importProgress: _importProgress,
                  downloadProgress: downloadProgress,
                  folders: (folders.value ?? const [])
                      .where((folder) => folder.parentId == null)
                      .toList(),
                  onOpenFolder: (folder) => openLibraryFolder(context, folder),
                  onFolderAction: (folder, action) =>
                      handleFolderLibraryAction(context, ref, folder, action),
                  onDeleteSelected: account.ownerId == account.cloudUid
                      ? (selected) => handleSelectedMaterialsDeletion(
                          context,
                          ref,
                          selected,
                        )
                      : null,
                  onMaterialAction: (material, action) =>
                      handleMaterialLibraryAction(
                        context,
                        ref,
                        material,
                        action,
                      ),
                  onRetryFolders: folders.hasError
                      ? () => ref.invalidate(libraryFoldersProvider)
                      : null,
                  onRetry: () => ref.invalidate(libraryViewModelProvider),
                  onOpen: (material) => Navigator.of(context).push(
                    MaterialPageRoute<void>(
                      builder: (_) => PlayerPage(material: material),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
      bottomNavigationBar: widget.embedded
          ? null
          : const RecentPlaybackMiniPlayer(),
    );
  }
}
