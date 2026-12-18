import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../player/services/playback_prewarm_coordinator.dart';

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
import 'library_prewarm_binding.dart';

final class LibraryMaterialList extends StatefulWidget {
  const LibraryMaterialList({
    super.key,
    required this.library,
    required this.materials,
    required this.gridMode,
    this.groupBySubtitles = false,
    this.prewarmBinding,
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
  final LibraryPrewarmBinding? prewarmBinding;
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

final class _LibraryMaterialListState extends State<LibraryMaterialList>
    with WidgetsBindingObserver {
  bool _selecting = false;
  bool _deleting = false;
  final Set<String> _selectedMaterialIds = {};

  final _viewport = GlobalKey();
  final _tileKeys = <String, GlobalKey>{};
  PlaybackPrewarmCoordinator? _prewarm;
  LearningMaterial? _recent;
  bool _foreground = true;
  bool _routeVisible = true;
  bool _playerBusy = false;
  bool _scrolling = false;
  bool _scanQueued = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    final lifecycle = WidgetsBinding.instance.lifecycleState;
    _foreground = lifecycle == null || lifecycle == AppLifecycleState.resumed;
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _prewarm?.cancel(owner: this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _foreground = state == AppLifecycleState.resumed;
    if (!_foreground) {
      _prewarm?.cancel(owner: this);
    } else {
      _queueScan();
    }
  }

  void _queueScan() {
    if (_scanQueued || _prewarm == null) return;
    _scanQueued = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _scanQueued = false;
      if (!mounted) return;
      final coordinator = _prewarm;
      if (coordinator == null) return;
      if (!_foreground ||
          !_routeVisible ||
          _playerBusy ||
          _scrolling ||
          _selecting ||
          !widget.library.hasValue) {
        coordinator.cancel(owner: this);
        return;
      }
      final viewport = _viewport.currentContext?.findRenderObject();
      if (viewport is! RenderBox || !viewport.hasSize || !viewport.attached) {
        return;
      }
      final bounds = viewport.localToGlobal(Offset.zero) & viewport.size;
      final visible = <LearningMaterial>[];
      for (final material in widget.materials) {
        final box = _tileKeys[material.id]?.currentContext?.findRenderObject();
        if (box is! RenderBox || !box.hasSize || !box.attached) continue;
        final rect = box.localToGlobal(Offset.zero) & box.size;
        if (bounds.overlaps(rect)) visible.add(material);
      }
      coordinator.schedule(this, [?_recent, ...visible]);
    });
  }

  bool _observeScroll(ScrollNotification notification) {
    if (notification.depth != 0) return false;
    if (notification is ScrollStartNotification) {
      _scrolling = true;
      _prewarm?.cancel(owner: this);
    } else if (notification is ScrollEndNotification) {
      _scrolling = false;
      _queueScan();
    }
    return false;
  }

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
    final ids = widget.materials.map((m) => m.id).toSet();
    _tileKeys.removeWhere((id, _) => !ids.contains(id));
    _queueScan();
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
  Widget build(BuildContext context) {
    final next = widget.prewarmBinding?.coordinator;
    if (!identical(next, _prewarm)) {
      _prewarm?.cancel(owner: this);
      _prewarm = next;
    }
    if (next != null) {
      _routeVisible = ModalRoute.isCurrentOf(context) ?? true;
      _playerBusy = widget.prewarmBinding!.playerBusy;
      _recent = widget.prewarmBinding!.recent;
      _queueScan();
    }
    return Center(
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
  }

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
    final scrollable =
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
    final list = NotificationListener<ScrollNotification>(
      key: _viewport,
      onNotification: _observeScroll,
      child: scrollable,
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
        progress.audioCached ? '音訊已下載，字幕同步未完成' : '離線下載失敗',
    },
    progress: switch (progress.phase) {
      CloudDownloadPhase.queued => 0,
      CloudDownloadPhase.audio => progress.fraction,
      CloudDownloadPhase.subtitles => 1,
      CloudDownloadPhase.failed => null,
    },
    failed: progress.phase == CloudDownloadPhase.failed,
  );

  Widget _materialTile(LearningMaterial material) => _MaterialTile(
    key: _prewarm == null
        ? null
        : _tileKeys.putIfAbsent(material.id, GlobalKey.new),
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
    onTap: () {
      if (_selecting) {
        _toggleSelection(material);
      } else {
        _prewarm?.cancel();
        widget.onOpen(material);
      }
    },
  );
}

final class _MaterialTile extends StatelessWidget {
  const _MaterialTile({
    super.key,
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
      subtitle: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(_dateAndDuration, maxLines: 1, overflow: TextOverflow.ellipsis),
          if (material.publishedAt != null)
            Text(
              '${material.sourceChannelName ?? 'YouTube'} · ${material.publishedAtPrecision == 'estimated' ? '約 ' : ''}${material.publishedAt!.toLocal().toIso8601String().substring(0, 10)} 上傳',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          Text(_assetDetails, maxLines: 1, overflow: TextOverflow.ellipsis),
          if (downloadProgress?.phase == CloudDownloadPhase.failed)
            Text(
              _failedDownloadLabel,
              style: TextStyle(color: Theme.of(context).colorScheme.error),
            ),
        ],
      ),
      trailing: selecting
          ? null
          : LibraryItemMenu(
              availableActions: material.isPlatform
                  ? const {
                      LibraryItemAction.downloadOffline,
                      LibraryItemAction.information,
                    }
                  : const {
                      LibraryItemAction.multiSelect,
                      LibraryItemAction.rename,
                      LibraryItemAction.move,
                      LibraryItemAction.delete,
                      LibraryItemAction.importSubtitles,
                      LibraryItemAction.information,
                    },
              onSelected: onAction,
              showOfflineDownload:
                  downloadProgress != null ||
                  !material.hasOfflineAudio ||
                  material.cloudAudioUpdateAvailable ||
                  downloadProgress?.phase == CloudDownloadPhase.failed,
              offlineDownloadInProgress:
                  downloadProgress != null &&
                  downloadProgress?.phase != CloudDownloadPhase.failed,
              offlineUpdateAvailable: material.cloudAudioUpdateAvailable,
            ),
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
          else
            SizedBox.square(
              dimension: 48,
              child: CircularProgressIndicator(
                value: switch (progress.phase) {
                  CloudDownloadPhase.queued => 0,
                  CloudDownloadPhase.audio => progress.fraction,
                  _ => null,
                },
                strokeWidth: 2.5,
                semanticsLabel: '離線下載進度',
              ),
            ),
        ],
      ),
    );
  }

  String get _dateAndDuration {
    final date = material.downloadedAt?.toLocal();
    final dateLabel = date == null
        ? '尚未下載'
        : '${date.year.toString().padLeft(4, '0')}-'
              '${date.month.toString().padLeft(2, '0')}-'
              '${date.day.toString().padLeft(2, '0')}';
    final duration = material.durationMs;
    return duration == null || duration <= 0
        ? dateLabel
        : '$dateLabel · ${_formatDuration(duration)}';
  }

  String get _assetDetails {
    final details = <String>[];
    if (material.byteLength > 0) details.add(_formatBytes(material.byteLength));
    details.add('字幕 ${material.subtitleTracks.length}');
    details.add('音軌 ${material.audioTrackCount}');
    return details.join(' · ');
  }

  String get _failedDownloadLabel =>
      downloadProgress!.audioCached ? '音訊已下載，字幕同步未完成' : '離線下載失敗';
}

String _formatBytes(int bytes) {
  const megabyte = 1024 * 1024;
  const gigabyte = 1024 * megabyte;
  if (bytes >= gigabyte) return '${(bytes / gigabyte).toStringAsFixed(1)} GB';
  if (bytes >= megabyte) return '${(bytes / megabyte).toStringAsFixed(1)} MB';
  return '${(bytes / 1024).toStringAsFixed(0)} KB';
}

String _formatDuration(int durationMs) {
  final seconds = durationMs ~/ 1000;
  final hours = seconds ~/ 3600;
  final minutes = (seconds % 3600) ~/ 60;
  final remainder = seconds % 60;
  if (hours > 0) {
    return '$hours:${minutes.toString().padLeft(2, '0')}:'
        '${remainder.toString().padLeft(2, '0')}';
  }
  return '${minutes.toString().padLeft(2, '0')}:'
      '${remainder.toString().padLeft(2, '0')}';
}

String _audioStatus(CloudDownloadProgress progress) {
  final fraction = progress.fraction;
  return fraction == null ? '正在下載音訊' : '正在下載音訊 · ${(fraction * 100).round()}%';
}
