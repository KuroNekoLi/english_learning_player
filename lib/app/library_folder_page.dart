import '../features/library/widgets/library_publication_filter_menu.dart';
import '../features/library/domain/publication_filter.dart';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/db/account_database_providers.dart';
import '../features/library/library_folder_repository.dart';
import '../features/library/library_folder_view_model.dart';
import '../features/library/library_view_model.dart';
import '../features/library/material_repository.dart';
import '../features/library/widgets/library_material_list.dart';
import '../features/library/widgets/library_prewarm_binding.dart';
import '../features/library/widgets/library_subtitle_grouping_menu.dart';
import '../features/library/widgets/library_material_picker.dart';
import '../features/library/widgets/library_item_actions.dart';
import '../features/library/services/media_selection_import_service.dart';
import '../features/player/player_page.dart';
import '../features/sync/firebase_sync_view_model.dart';

void openLibraryFolder(BuildContext context, LibraryFolder folder) {
  Navigator.of(context).push(
    MaterialPageRoute<void>(builder: (_) => LibraryFolderPage(folder: folder)),
  );
}

final class LibraryFolderPage extends ConsumerStatefulWidget {
  const LibraryFolderPage({super.key, required this.folder});

  final LibraryFolder folder;

  @override
  ConsumerState<LibraryFolderPage> createState() => _LibraryFolderPageState();
}

final class _LibraryFolderPageState extends ConsumerState<LibraryFolderPage> {
  bool _adding = false;
  bool _importing = false;
  bool _groupBySubtitles = false;
  PublicationFilter _publicationFilter = const PublicationFilter();
  List<MediaFileImportProgress> _importProgress = const [];

  Future<void> _addMaterial() async {
    setState(() => _adding = true);
    try {
      final all = ref.read(libraryViewModelProvider).requireValue;
      final current = ref
          .read(folderMaterialsProvider(widget.folder.id))
          .requireValue;
      final ids = current.map((material) => material.id).toSet();
      final material = await pickLibraryMaterial(
        context,
        title: '加入教材',
        materials: all.where((material) => !ids.contains(material.id)).toList(),
        emptyMessage: all.isEmpty ? '請先在教材庫匯入或下載教材。' : '所有教材都已加入此資料夾。',
      );
      if (material == null || !mounted) return;
      await ref
          .read(libraryFoldersProvider.notifier)
          .add(widget.folder.id, material);
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(const SnackBar(content: Text('無法加入教材，請稍後重試。')));
      }
    } finally {
      if (mounted) setState(() => _adding = false);
    }
  }

  Future<void> _importMediaIntoFolder() async {
    if (_importing) return;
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
      for (final material in result.importedMaterials) {
        await ref
            .read(libraryFoldersProvider.notifier)
            .add(widget.folder.id, material);
      }
      if (!mounted) return;
      final failures = result.audioFailures + result.subtitleFailures;
      final message =
          result.learningImported +
                  result.learningFailures +
                  result.unmatchedLearning >
              0
          ? '學習教材 ${result.learningImported}、未配對 ${result.unmatchedLearning}、失敗 ${result.learningFailures}；音訊 ${result.importedMaterials.length}、字幕 ${result.subtitlesImported}、媒體失敗 $failures。'
          : result.importedMaterials.isNotEmpty
          ? '已匯入 ${result.importedMaterials.length} 個教材至「${widget.folder.title}」'
                '${failures > 0 ? '；另有 $failures 個檔案失敗' : '。'}'
          : result.subtitlesImported > 0
          ? '已匯入 ${result.subtitlesImported} 條字幕軌。'
          : failures > 0
          ? '匯入失敗 $failures 個檔案，請重試。'
          : '沒有新增教材。';
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(message)));
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('無法匯入媒體至此資料夾，請確認檔案格式後重試。')),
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

  @override
  Widget build(BuildContext context) {
    final account = ref.watch(accountScopeProvider);
    final prewarm = LibraryPrewarmBinding.watch(ref);
    final provider = folderMaterialsProvider(widget.folder.id);
    final materials = ref.watch(provider);
    final folders = ref.watch(libraryFoldersProvider);
    final downloadProgress = ref.watch(
      firebaseSyncViewModelProvider.select((state) => state.downloadProgress),
    );
    final allMaterials = materials.value ?? const <LearningMaterial>[];
    final visible = _publicationFilter.apply(allMaterials, DateTime.now());

    final current = folders.value
        ?.where((item) => item.id == widget.folder.id)
        .firstOrNull;
    if (folders.hasValue && current == null) {
      return Scaffold(
        appBar: AppBar(title: Text(widget.folder.title)),
        body: const Center(child: Text('這個資料夾已移除。')),
      );
    }
    return Scaffold(
      appBar: AppBar(
        title: Text(current?.title ?? widget.folder.title),
        actions: [
          IconButton(
            tooltip: '匯入媒體至此資料夾',
            onPressed: _importing ? null : _importMediaIntoFolder,
            icon: const Icon(Icons.file_download_outlined),
          ),
          IconButton(
            tooltip: '從教材庫加入教材',
            onPressed: _adding || !materials.hasValue ? null : _addMaterial,
            icon: const Icon(Icons.playlist_add),
          ),
          LibraryPublicationFilterMenu(
            filter: _publicationFilter,
            materials: allMaterials,
            onChanged: (value) => setState(() => _publicationFilter = value),
          ),
          LibrarySubtitleGroupingMenu(
            grouped: _groupBySubtitles,
            onChanged: (value) => setState(() => _groupBySubtitles = value),
          ),
        ],
      ),
      body: LibraryMaterialList(
        key: ValueKey(account.ownerId),
        prewarmBinding: prewarm,
        library: materials,
        materials: visible,
        downloadProgress: [
          for (final material in visible) ?downloadProgress[material.id],
        ],
        gridMode: false,
        groupBySubtitles: _groupBySubtitles,
        importProgress: _importProgress,
        folders: (folders.value ?? const [])
            .where((item) => item.parentId == widget.folder.id)
            .toList(),
        onOpenFolder: (folder) => openLibraryFolder(context, folder),
        emptyMessage: '此資料夾尚無教材',
        onFolderAction: (folder, action) =>
            handleFolderLibraryAction(context, ref, folder, action),
        onDeleteSelected: account.ownerId == account.cloudUid
            ? (selected) =>
                  handleSelectedMaterialsDeletion(context, ref, selected)
            : null,
        onMaterialAction: (material, action) => handleMaterialLibraryAction(
          context,
          ref,
          material,
          action,
          sourceFolderId: widget.folder.id,
        ),
        onRetry: () {
          ref.invalidate(libraryViewModelProvider);
          ref.invalidate(provider);
        },
        onOpen: (material) => Navigator.of(context).push(
          MaterialPageRoute<void>(
            builder: (_) => PlayerPage(material: material),
          ),
        ),
      ),
    );
  }
}
