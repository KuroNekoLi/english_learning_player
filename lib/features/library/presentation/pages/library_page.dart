import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../../../core/account/account_scope_providers.dart';
import '../../../../core/design_system/editorial_components.dart';
import '../../../../core/files/folder_grant.dart';
import '../../../auth/web/web_account_page.dart';
import '../../../bookmarks/bookmarks_page.dart';
import '../../../dictionary/widgets/word_bank_page.dart';
import '../../../player/player_page.dart';
import '../../../player/widgets/playback_history_page.dart';
import '../../../player/widgets/recent_playback_mini_player.dart';
import '../../../sync/firebase_sync_view_model.dart';
import '../../../sync/widgets/sync_activity_banner.dart';
import '../../domain/material_repository.dart';
import '../../domain/publication_filter.dart';
import '../../folder_source_view_model.dart';
import '../../library_folder_view_model.dart';
import '../../library_view_model.dart';
import '../../services/media_selection_import_service.dart';
import '../../widgets/cloud_material_retrieval_page.dart';
import '../../widgets/library_actions_menu.dart';
import '../../widgets/library_item_actions.dart';
import '../../widgets/library_material_list.dart';
import '../../widgets/library_prewarm_binding.dart';
import '../../widgets/library_publication_filter_menu.dart';
import '../../widgets/library_subtitle_grouping_menu.dart';
import '../../widgets/source_management_page.dart';
import 'cloud_material_retrieval_route.dart';
import 'library_folder_page.dart';

/// Convenience wrapper preserving the Web library page configuration.
final class WebLibraryPage extends StatelessWidget {
  const WebLibraryPage({super.key, this.embedded = false});
  final bool embedded;

  @override
  Widget build(BuildContext context) => LibraryPage(
    embedded: embedded,
    enableNativeFolderSources: false,
    enableSearchAndGrid: false,
  );
}

class LibraryPage extends ConsumerStatefulWidget {
  const LibraryPage({
    super.key,
    this.embedded = false,
    this.enableNativeFolderSources = true,
    this.enableSearchAndGrid = true,
  });

  final bool embedded;
  final bool enableNativeFolderSources;
  final bool enableSearchAndGrid;

  @override
  ConsumerState<LibraryPage> createState() => _LibraryPageState();
}

class _LibraryPageState extends ConsumerState<LibraryPage> {
  final _searchController = TextEditingController();
  bool _searching = false;
  bool _gridMode = false;
  bool _groupBySubtitles = false;
  PublicationFilter _publicationFilter = const PublicationFilter();
  bool _importing = false;
  bool _connectingFolder = false;
  List<MediaFileImportProgress> _importProgress = const [];

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  Future<void> _importAudio(BuildContext context) async {
    setState(() {
      _importing = true;
      _importProgress = const [];
    });
    try {
      final result = await ref.read(libraryImportProvider)(
        onProgress: (progress) {
          if (!mounted) return;
          setState(() => _importProgress = progress);
        },
      );
      if (result == null || !context.mounted) return;
      final message = _formatImportMessage(result);
      if (message != null) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(message)));
      }
    } catch (_) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              widget.enableNativeFolderSources
                  ? '音訊匯入失敗'
                  : '匯入失敗，請確認檔案格式與瀏覽器儲存空間。',
            ),
          ),
        );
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

  String? _formatImportMessage(MediaSelectionImportResult result) {
    if (!widget.enableNativeFolderSources) {
      return '音訊 ${result.importedMaterials.length} 個、'
          '字幕 ${result.subtitlesImported} 條；'
          '學習教材 ${result.learningImported}、未配對 ${result.unmatchedLearning}、失敗 ${result.learningFailures}；'
          '失敗 ${result.audioFailures + result.subtitleFailures}、'
          '未配對 SRT ${result.unmatchedSubtitles}、'
          '歧義 ${result.ambiguousSubtitles}。';
    }
    if (result.learningImported +
            result.learningFailures +
            result.unmatchedLearning >
        0) {
      return '學習教材 ${result.learningImported}、未配對 ${result.unmatchedLearning}、失敗 ${result.learningFailures}；'
          '音訊失敗 ${result.audioFailures}、字幕失敗 ${result.subtitleFailures}、未配對 SRT ${result.unmatchedSubtitles}、字幕歧義 ${result.ambiguousSubtitles}。';
    }
    if (result.audioFailures > 0 || result.subtitleFailures > 0) {
      return '音訊失敗 ${result.audioFailures}，字幕失敗 ${result.subtitleFailures}，'
          '字幕歧義 ${result.ambiguousSubtitles}';
    }
    if (result.ambiguousSubtitles > 0) {
      return '字幕檔名有歧義 ${result.ambiguousSubtitles} 組，未自動匯入';
    }
    if (result.unmatchedSubtitles > 0) {
      return '音訊已匯入，${result.unmatchedSubtitles} 個 SRT 未能依檔名配對。';
    }
    if (result.subtitlesImported > 0) {
      return '音訊與 ${result.subtitlesImported} 條字幕軌已匯入。';
    }
    return null;
  }

  void _openSourceManagement() {
    Navigator.of(context).push(
      MaterialPageRoute<void>(builder: (_) => const SourceManagementPage()),
    );
  }

  Future<void> _connectFolderSource() async {
    if (_connectingFolder) return;
    setState(() => _connectingFolder = true);
    try {
      await ref.read(folderSourceViewModelProvider.notifier).connect();
      if (!mounted) return;
      final result = ref.read(folderSourceViewModelProvider);
      final message = result.error;
      if (message != null) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(message)));
      } else if (result.conflicts.isNotEmpty) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('有 ${result.conflicts.length} 項匯入衝突等待處理'),
            action: SnackBarAction(
              label: '查看',
              onPressed: _openSourceManagement,
            ),
          ),
        );
      } else if (result.grantStatus == GrantStatus.valid) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              '已連結「${result.displayLabel ?? '資料夾'}」，'
              '找到 ${result.availableCount + result.pendingCount} 個檔案。',
            ),
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _connectingFolder = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final account = ref.watch(accountScopeProvider);
    final prewarm = LibraryPrewarmBinding.watch(ref);
    final library = ref.watch(libraryViewModelProvider);
    final folderSource = widget.enableNativeFolderSources
        ? ref.watch(folderSourceViewModelProvider)
        : null;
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
    final query = _searchController.text.trim().toLowerCase();
    final visibleMaterials = widget.enableSearchAndGrid
        ? _publicationFilter.apply(
            materials
                .where(
                  (material) => query.isEmpty
                      ? _publicationFilter.active ||
                            !assigned.contains(material.id)
                      : material.title.toLowerCase().contains(query),
                )
                .toList(),
            DateTime.now(),
          )
        : materials.where((item) => !assigned.contains(item.id)).toList();

    return Scaffold(
      appBar: _buildAppBar(context, library, materials),
      body: LayoutBuilder(
        builder: (context, constraints) {
          final listBody = Column(
            children: [
              SyncActivityBanner(
                syncing: syncState.syncing,
                downloading: syncState.isDownloading,
                phaseLabel: syncState.phase?.label,
              ),
              Expanded(
                child: _constrainList(
                  LibraryMaterialList(
                    key: ValueKey(account.ownerId),
                    prewarmBinding: prewarm,
                    library: library,
                    heading: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        const EditorialPageHeading(
                          eyebrow: 'LISTENING LIBRARY',
                          title: '我的教材',
                        ),
                        if (!widget.embedded)
                          CloudMaterialLibraryEntry(
                            onOpen: () =>
                                openCloudMaterialRetrieval(context, account),
                          ),
                      ],
                    ),
                    materials: visibleMaterials,
                    gridMode: widget.enableSearchAndGrid ? _gridMode : false,
                    groupBySubtitles: _groupBySubtitles,
                    importProgress: [
                      ..._importProgress,
                      if (folderSource != null) ...folderSource.importProgress,
                    ],
                    downloadProgress: downloadProgress,
                    folders: (folders.value ?? const [])
                        .where(
                          (folder) => query.isEmpty || !widget.enableSearchAndGrid
                              ? folder.parentId == null
                              : folder.title.toLowerCase().contains(query),
                        )
                        .toList(),
                    onOpenFolder: (folder) =>
                        openLibraryFolder(context, folder),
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
            ],
          );
          if (!widget.enableSearchAndGrid ||
              widget.embedded ||
              constraints.maxWidth < 900) {
            return listBody;
          }
          return Row(
            children: [
              _LibraryDesktopSidebar(
                onOpenSourceManagement: _openSourceManagement,
              ),
              const VerticalDivider(width: 1),
              Expanded(child: listBody),
            ],
          );
        },
      ),
      bottomNavigationBar: widget.embedded
          ? null
          : const RecentPlaybackMiniPlayer(),
    );
  }

  Widget _constrainList(Widget child) => widget.enableSearchAndGrid
      ? child
      : Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 1000),
            child: child,
          ),
        );

  AppBar _buildAppBar(
    BuildContext context,
    AsyncValue<List<LearningMaterial>> library,
    List<LearningMaterial> materials,
  ) => AppBar(
    title: _searching
        ? TextField(
            controller: _searchController,
            autofocus: true,
            decoration: const InputDecoration(
              hintText: '搜尋教材',
              border: InputBorder.none,
            ),
            onChanged: (_) => setState(() {}),
          )
        : const EditorialMasthead('LIBRARY', '教材庫'),
    actions: [
      if (!widget.embedded) const OpenWordBankButton(),
      if (!widget.enableNativeFolderSources)
        IconButton(
          tooltip: '我的收藏',
          icon: const Icon(Icons.bookmark_border),
          onPressed: () => Navigator.of(context).push(
            MaterialPageRoute<void>(builder: (_) => const BookmarksPage()),
          ),
        ),
      IconButton(
        tooltip: '播放紀錄',
        onPressed: () => Navigator.of(context).push(
          MaterialPageRoute<void>(builder: (_) => const PlaybackHistoryPage()),
        ),
        icon: const Icon(Icons.history),
      ),
      if (widget.enableSearchAndGrid)
        IconButton(
          tooltip: _searching ? '關閉搜尋' : '搜尋',
          onPressed: () => setState(() {
            _searching = !_searching;
            if (!_searching) _searchController.clear();
          }),
          icon: Icon(_searching ? Icons.close : Icons.search),
        ),
      if (widget.enableSearchAndGrid)
        LibraryActionsMenu(
          onImportMedia: library.isLoading || _importing
              ? null
              : () => _importAudio(context),
          onImportFolder:
              !widget.enableNativeFolderSources || _connectingFolder
              ? null
              : _connectFolderSource,
        ),
      if (widget.enableSearchAndGrid)
        LibraryPublicationFilterMenu(
          filter: _publicationFilter,
          materials: materials,
          onChanged: (value) => setState(() => _publicationFilter = value),
        ),
      LibrarySubtitleGroupingMenu(
        grouped: _groupBySubtitles,
        onChanged: (value) => setState(() {
          _groupBySubtitles = value;
          if (value) _gridMode = false;
        }),
        gridMode: widget.enableSearchAndGrid ? _gridMode : null,
        onGridModeChanged: widget.enableSearchAndGrid
            ? (value) => setState(() => _gridMode = value)
            : null,
      ),
      if (!widget.enableSearchAndGrid)
        LibraryActionsMenu(
          onImportMedia: _importing ? null : () => _importAudio(context),
        ),
      if (!widget.embedded && widget.enableNativeFolderSources)
        IconButton(
          tooltip: '設定與來源管理',
          onPressed: _openSourceManagement,
          icon: const Icon(Icons.settings_outlined),
        ),
      if (!widget.embedded && !widget.enableNativeFolderSources)
        IconButton(
          tooltip: '帳號與同步',
          onPressed: () => Navigator.of(context).push(
            MaterialPageRoute<void>(builder: (_) => const WebAccountPage()),
          ),
          icon: const Icon(Icons.account_circle_outlined),
        ),
    ],
  );
}

class _LibraryDesktopSidebar extends StatelessWidget {
  const _LibraryDesktopSidebar({required this.onOpenSourceManagement});
  final VoidCallback onOpenSourceManagement;

  @override
  Widget build(BuildContext context) => SizedBox(
    width: 260,
    child: Padding(
      padding: const EdgeInsets.all(24),
      child: ListView(
        children: [
          Text(
            'EDITORIAL READER',
            style: Theme.of(context).textTheme.labelSmall?.copyWith(
              color: Theme.of(context).colorScheme.primary,
              letterSpacing: 1.1,
            ),
          ),
          const SizedBox(height: 12),
          Text(
            'English Learning',
            style: Theme.of(context).textTheme.headlineSmall,
          ),
          const SizedBox(height: 8),
          Text('離線教材庫', style: Theme.of(context).textTheme.bodySmall),
          const SizedBox(height: 24),
          const Divider(),
          const ListTile(
            leading: Icon(Icons.book_outlined),
            title: Text('教材庫'),
            selected: true,
          ),
          ListTile(
            leading: const Icon(Icons.collections_bookmark_outlined),
            title: const Text('我的單字庫'),
            onTap: () => Navigator.of(context).push(
              MaterialPageRoute<void>(builder: (_) => const WordBankPage()),
            ),
          ),
          ListTile(
            leading: const Icon(Icons.bookmark_border),
            title: const Text('我的收藏'),
            onTap: () => Navigator.of(context).push(
              MaterialPageRoute<void>(builder: (_) => const BookmarksPage()),
            ),
          ),
          ListTile(
            leading: const Icon(Icons.settings_outlined),
            title: const Text('設定與來源管理'),
            onTap: onOpenSourceManagement,
          ),
        ],
      ),
    ),
  );
}
