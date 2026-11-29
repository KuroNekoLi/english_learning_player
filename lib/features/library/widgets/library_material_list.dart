import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../../core/design_system/editorial_components.dart';
import '../../../core/design_system/editorial_tokens.dart';
import '../../../core/sync/sync_contracts.dart';
import '../library_folder_repository.dart';
import '../material_repository.dart';
import '../services/media_selection_import_service.dart';
import 'audio_transfer_tile.dart';
import 'importing_audio_tile.dart';
import 'library_item_menu.dart';

final class LibraryMaterialList extends StatefulWidget {
  const LibraryMaterialList({
    super.key,
    required this.library,
    required this.materials,
    required this.gridMode,
    this.groupBySubtitles = false,
    this.importProgress = const [],
    this.downloadProgress = const [],
    this.folders = const [],
    this.onOpenFolder,
    this.onFolderAction,
    this.onMaterialAction,
    this.onDeleteSelected,
    this.onRetryFolders,
    this.heading,
    this.emptyMessage = '目前沒有教材',
    required this.onRetry,
    required this.onOpen,
  });

  final AsyncValue<List<LearningMaterial>> library;
  final List<LearningMaterial> materials;
  final bool gridMode;
  final bool groupBySubtitles;
  final List<MediaFileImportProgress> importProgress;
  final List<CloudDownloadProgress> downloadProgress;
  final List<LibraryFolder> folders;
  final ValueChanged<LibraryFolder>? onOpenFolder;
  final void Function(LibraryFolder, LibraryItemAction)? onFolderAction;
  final void Function(LearningMaterial, LibraryItemAction)? onMaterialAction;
  final Future<bool> Function(List<LearningMaterial>)? onDeleteSelected;
  final VoidCallback? onRetryFolders;
  final String emptyMessage;
  final Widget? heading;
  final VoidCallback onRetry;
  final ValueChanged<LearningMaterial> onOpen;

  @override
  State<LibraryMaterialList> createState() => _LibraryMaterialListState();
}

final class _LibraryMaterialListState extends State<LibraryMaterialList> {
  bool _selecting = false;
  bool _deleting = false;
  final Set<String> _selectedMaterialIds = {};

  void _toggleSelection(LearningMaterial material) {
    if (_deleting) return;
    setState(() {
      if (!_selectedMaterialIds.add(material.id)) {
        _selectedMaterialIds.remove(material.id);
      }
    });
  }

  void _startSelection(LearningMaterial material) {
    setState(() {
      _selecting = true;
      _selectedMaterialIds.add(material.id);
    });
  }

  void _stopSelection() {
    setState(() {
      _selecting = false;
      _selectedMaterialIds.clear();
    });
  }

  @override
  void didUpdateWidget(covariant LibraryMaterialList oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.library.hasValue) {
      _selectedMaterialIds.retainAll(widget.materials.map((item) => item.id));
    }
  }

  Future<void> _deleteSelection(List<LearningMaterial> materials) async {
    final delete = widget.onDeleteSelected;
    if (_deleting || delete == null || materials.isEmpty) return;
    setState(() => _deleting = true);
    try {
      if (await delete(materials) && mounted) _stopSelection();
    } finally {
      if (mounted) setState(() => _deleting = false);
    }
  }

  @override
  Widget build(BuildContext context) => Center(
    child: ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 920),
      child: widget.library.when(
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (_, _) => Center(
          child: TextButton(
            onPressed: widget.onRetry,
            child: const Text('無法讀取教材，重試'),
          ),
        ),
        data: (_) => widget.heading == null
            ? _content()
            : Column(
                children: [
                  widget.heading!,
                  Expanded(child: _content()),
                ],
              ),
      ),
    ),
  );

  Widget _content() {
    final localIds = widget.materials.map((material) => material.id).toSet();
    final pendingDownloads = widget.downloadProgress
        .where((progress) => !localIds.contains(progress.materialId))
        .toList();
    final prefixCount =
        widget.folders.length +
        (widget.onRetryFolders == null ? 0 : 1) +
        widget.importProgress.length +
        pendingDownloads.length;
    final withSubtitles = widget.materials
        .where((material) => material.subtitleTracks.isNotEmpty)
        .toList(growable: false);
    final withoutSubtitles = widget.materials
        .where((material) => material.subtitleTracks.isEmpty)
        .toList(growable: false);
    final sectionCount = widget.groupBySubtitles
        ? (withSubtitles.isEmpty ? 0 : 1) + (withoutSubtitles.isEmpty ? 0 : 1)
        : 0;
    final itemCount = prefixCount + widget.materials.length + sectionCount;
    if (itemCount == 0) return Center(child: Text(widget.emptyMessage));
    const padding = EdgeInsets.all(16);
    final list =
        widget.gridMode &&
            !widget.groupBySubtitles &&
            MediaQuery.textScalerOf(context).scale(14) <= 18
        ? GridView.builder(
            padding: padding,
            gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
              maxCrossAxisExtent: 360,
              mainAxisExtent: 124,
              crossAxisSpacing: 8,
              mainAxisSpacing: 8,
            ),
            itemCount: itemCount,
            itemBuilder: (context, index) => _itemAt(index, pendingDownloads),
          )
        : ListView.builder(
            padding: padding,
            itemCount: itemCount,
            itemBuilder: (context, index) => _itemAt(index, pendingDownloads),
          );
    if (!_selecting) return list;
    final selected = widget.materials
        .where((item) => _selectedMaterialIds.contains(item.id))
        .toList(growable: false);
    return Column(
      children: [
        Material(
          color: Theme.of(context).colorScheme.secondaryContainer,
          child: SizedBox(
            width: double.infinity,
            child: Padding(
              padding: const EdgeInsets.symmetric(
                horizontal: EditorialSpacing.lg,
              ),
              child: Wrap(
                alignment: WrapAlignment.spaceBetween,
                crossAxisAlignment: WrapCrossAlignment.center,
                spacing: EditorialSpacing.sm,
                children: [
                  Text('已選取 ${selected.length} 個教材'),
                  Wrap(
                    children: [
                      if (widget.onDeleteSelected != null)
                        TextButton(
                          style: TextButton.styleFrom(
                            foregroundColor: EditorialColors.of(context).error,
                          ),
                          onPressed: _deleting || selected.isEmpty
                              ? null
                              : () => _deleteSelection(selected),
                          child: const Text('刪除所選'),
                        ),
                      TextButton(
                        onPressed: _deleting ? null : _stopSelection,
                        child: const Text('完成'),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ),
        Expanded(child: list),
      ],
    );
  }

  Widget _itemAt(int index, List<CloudDownloadProgress> pendingDownloads) {
    if (widget.onRetryFolders != null) {
      if (index == 0) {
        return TextButton(
          onPressed: widget.onRetryFolders,
          child: const Text('無法讀取資料夾，重試'),
        );
      }
      index--;
    }
    if (index < widget.folders.length) {
      final folder = widget.folders[index];
      return EditorialListRow(
        child: ListTile(
          leading: const Icon(Icons.folder_outlined),
          title: Text(folder.title),
          subtitle: Text('${folder.materialCount} 個教材'),
          trailing: widget.onFolderAction == null
              ? null
              : LibraryItemMenu(
                  folder: true,
                  onSelected: (action) =>
                      widget.onFolderAction?.call(folder, action),
                ),
          minVerticalPadding: 12,
          onTap: () => widget.onOpenFolder?.call(folder),
        ),
      );
    }
    index -= widget.folders.length;
    if (index < widget.importProgress.length) {
      return ImportingAudioTile(progress: widget.importProgress[index]);
    }
    final downloadIndex = index - widget.importProgress.length;
    if (downloadIndex < pendingDownloads.length) {
      return _downloadTile(pendingDownloads[downloadIndex]);
    }
    final materialIndex = downloadIndex - pendingDownloads.length;
    if (!widget.groupBySubtitles) {
      return _materialTile(widget.materials[materialIndex]);
    }
    var groupedIndex = materialIndex;
    if (withSubtitlesForRows.isNotEmpty) {
      if (groupedIndex == 0) {
        return _subtitleSection('有字幕', withSubtitlesForRows.length);
      }
      groupedIndex--;
      if (groupedIndex < withSubtitlesForRows.length) {
        return _materialTile(withSubtitlesForRows[groupedIndex]);
      }
      groupedIndex -= withSubtitlesForRows.length;
    }
    if (withoutSubtitlesForRows.isNotEmpty) {
      if (groupedIndex == 0) {
        return _subtitleSection('無字幕', withoutSubtitlesForRows.length);
      }
      groupedIndex--;
      return _materialTile(withoutSubtitlesForRows[groupedIndex]);
    }
    throw RangeError.index(materialIndex, widget.materials);
  }

  List<LearningMaterial> get withSubtitlesForRows => widget.materials
      .where((material) => material.subtitleTracks.isNotEmpty)
      .toList(growable: false);

  List<LearningMaterial> get withoutSubtitlesForRows => widget.materials
      .where((material) => material.subtitleTracks.isEmpty)
      .toList(growable: false);

  Widget _subtitleSection(String title, int count) => Semantics(
    header: true,
    child: Padding(
      padding: const EdgeInsets.fromLTRB(16, 20, 16, 8),
      child: Align(
        alignment: Alignment.centerLeft,
        child: Text(
          '$title · $count',
          style: Theme.of(context).textTheme.titleSmall,
        ),
      ),
    ),
  );

  Widget _downloadTile(CloudDownloadProgress progress) => AudioTransferTile(
    title: progress.title,
    statusText: switch (progress.phase) {
      CloudDownloadPhase.queued => '等待下載',
      CloudDownloadPhase.audio => _audioStatus(progress),
      CloudDownloadPhase.subtitles => '正在下載字幕',
      CloudDownloadPhase.failed =>
        progress.audioCached ? '教材同步未完成，請至帳號與同步重試' : '下載失敗，請至帳號與同步重試',
    },
    progress: switch (progress.phase) {
      CloudDownloadPhase.queued => 0,
      CloudDownloadPhase.audio => progress.fraction,
      CloudDownloadPhase.subtitles => 1,
      CloudDownloadPhase.failed => null,
    },
    failed: progress.phase == CloudDownloadPhase.failed,
  );

  String _audioStatus(CloudDownloadProgress progress) {
    final fraction = progress.fraction;
    return fraction == null
        ? '正在下載音訊'
        : '正在下載音訊 · ${(fraction * 100).round()}%';
  }

  Widget _materialTile(LearningMaterial material) => _MaterialTile(
    material: material,
    downloadProgress: widget.downloadProgress
        .where((progress) => progress.materialId == material.id)
        .firstOrNull,
    selecting: _selecting,
    selected: _selectedMaterialIds.contains(material.id),
    onSelected: _deleting ? null : () => _toggleSelection(material),
    onAction: (action) {
      if (action == LibraryItemAction.multiSelect) {
        _startSelection(material);
      } else {
        widget.onMaterialAction?.call(material, action);
      }
    },
    onTap: () =>
        _selecting ? _toggleSelection(material) : widget.onOpen(material),
  );
}

final class _MaterialTile extends StatelessWidget {
  const _MaterialTile({
    required this.material,
    required this.downloadProgress,
    required this.selecting,
    required this.selected,
    required this.onSelected,
    required this.onAction,
    required this.onTap,
  });

  final LearningMaterial material;
  final CloudDownloadProgress? downloadProgress;
  final bool selecting;
  final bool selected;
  final VoidCallback? onSelected;
  final ValueChanged<LibraryItemAction> onAction;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => EditorialListRow(
    child: ListTile(
      onTap: onTap,
      minVerticalPadding: 12,
      leading: selecting
          ? Checkbox(
              value: selected,
              semanticLabel: material.title,
              onChanged: onSelected == null ? null : (_) => onSelected!(),
            )
          : _leading(context),
      title: Text(material.title),
      subtitle: Text(
        _subtitleLabel,
        maxLines: 2,
        overflow: TextOverflow.ellipsis,
      ),
      trailing: selecting ? null : LibraryItemMenu(onSelected: onAction),
    ),
  );

  Widget _leading(BuildContext context) {
    if (downloadProgress == null) {
      return const Icon(Icons.headphones_outlined, size: 28);
    }
    final progress = downloadProgress!;
    final theme = Theme.of(context);
    return SizedBox.square(
      dimension: 48,
      child: Stack(
        alignment: Alignment.center,
        children: [
          const Icon(Icons.headphones_outlined, size: 28),
          if (progress.phase == CloudDownloadPhase.failed)
            Icon(Icons.error_outline, color: theme.colorScheme.error)
          else if (progress.phase == CloudDownloadPhase.subtitles)
            const SizedBox.square(
              dimension: 48,
              child: CircularProgressIndicator(
                value: null,
                strokeWidth: 2.5,
                semanticsLabel: '字幕下載進度',
              ),
            ),
        ],
      ),
    );
  }

  String get _statusLabel {
    final progress = downloadProgress;
    if (progress != null) {
      return switch (progress.phase) {
        CloudDownloadPhase.queued => '等待下載字幕',
        CloudDownloadPhase.audio => '音訊下載中',
        CloudDownloadPhase.subtitles => '正在下載字幕',
        CloudDownloadPhase.failed => '教材同步未完成，請至帳號與同步重試',
      };
    }
    return _statusLabelForMaterial(material.status);
  }

  String get _subtitleLabel {
    final tracks = material.subtitleTracks;
    final subtitleSummary = tracks.isEmpty
        ? '尚無字幕'
        : '字幕軌：${tracks.map(_trackLabel).join('、')}';
    return '$subtitleSummary · $_statusLabel';
  }

  String _trackLabel(MaterialSubtitleTrackSummary track) {
    final language = switch (track.languageTag.toLowerCase()) {
      'en' || 'eng' || 'en-us' || 'en-gb' => 'English',
      'zh' || 'zh-cn' || 'zh-hans' => '中文（簡體）',
      'zh-tw' || 'zh-hant' || 'zh-hk' => '中文（繁體）',
      _ => track.languageTag,
    };
    final selected = track.isSelected ? '（使用中）' : '';
    return '$language · ${track.sourceName}$selected';
  }

  String _statusLabelForMaterial(MaterialStatus status) => switch (status) {
    MaterialStatus.importing => '匯入中',
    MaterialStatus.localReady => '已下載，可離線播放',
    MaterialStatus.uploading => '同步中',
    MaterialStatus.cloudReady => '已同步',
    MaterialStatus.error => '需要檢查',
    MaterialStatus.archived => '已封存',
  };
}
