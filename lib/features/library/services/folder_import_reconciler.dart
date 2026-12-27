import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

import '../../../core/files/audio_file_type.dart';
import '../../../core/files/audio_import_source.dart';
import '../../../core/platform/folder_access_gateway.dart';
import '../../learning_content/domain/learning_document.dart';
import '../../learning_content/services/learning_sidecar_importer.dart';
import '../../subtitles/domain/standalone_subtitle_file_repository.dart';
import '../../subtitles/domain/subtitle_filename_matcher.dart';
import '../../subtitles/domain/subtitle_models.dart';
import '../../subtitles/services/subtitle_import_service.dart';
import '../domain/folder_import_choice.dart';
import '../domain/library_folder_repository.dart';
import '../domain/material_repository.dart';
import 'audio_import_service.dart';
import 'folder_import_destinations.dart';
import 'media_selection_import_service.dart';

typedef FolderImportProgressCallback = void Function(
  List<MediaFileImportProgress> progress,
);

typedef _MediaMatch = ({LearningMaterial? material, bool skip});
typedef _ConflictKey = ({String relativePath, String kind});

final class FolderImportReconciler {
  FolderImportReconciler({
    required this._gateway,
    required this._repository,
    required this._materials,
    required this._audioImporter,
    required this._subtitleImporter,
    required this._standaloneSubtitles,
    required this.ownerId,
    this.libraryFolders,
    this.learningImporter,
    this.choiceRepository,
    this.bindingId = 'primary-icloud-source',
    this.playlistTitle = 'iCloud 資料夾',
  });

  final FolderAccessGateway _gateway;
  final FolderReconciliationRepository _repository;
  final MaterialRepository _materials;
  final AudioImportService _audioImporter;
  final SubtitleImportService _subtitleImporter;
  final StandaloneSubtitleFileRepository _standaloneSubtitles;
  final String ownerId;
  final LibraryFolderRepository? libraryFolders;
  final FolderImportChoiceRepository? choiceRepository;
  final LearningSidecarImporter? learningImporter;
  final String bindingId;
  final String playlistTitle;
  final SubtitleFilenameMatcher _matcher = const SubtitleFilenameMatcher();

  Future<FolderReconciliationResult> reconcile() async =>
      reconcileInventory(await _gateway.scan(bindingId));

  Future<FolderReconciliationResult> reconcileInventory(
    List<FolderEntry> inventory, {
    String? sourceFolderName,
    String? sourceIdentity,
    FolderImportProgressCallback? onProgress,
  }) async {
    // A failed scan cannot imply source deletion. Mark absent only after a
    // complete inventory has been returned successfully.
    final ctx = await _buildContext(
      inventory: inventory,
      sourceFolderName: sourceFolderName,
      sourceIdentity: sourceIdentity,
      onProgress: onProgress,
    );
    await _reconcileMediaEntries(ctx);
    await _reconcileSubtitles(ctx);
    // Sidecars are considered only after all subtitle tracks have been saved.
    await _reconcileLearningSidecars(ctx);
    await _reconcileStandaloneSubtitles(ctx);
    await _finalizeMissingSources(ctx, inventory);
    return ctx.toResult();
  }

  Future<_ReconciliationContext> _buildContext({
    required List<FolderEntry> inventory,
    required String? sourceFolderName,
    required String? sourceIdentity,
    required FolderImportProgressCallback? onProgress,
  }) async {
    final choiceRepo = choiceRepository;
    final catalogBinding = sourceIdentity == null || choiceRepo == null
        ? bindingId
        : await choiceRepo.resolveBinding(bindingId, sourceIdentity);
    final choices = await choiceRepo?.choices(catalogBinding) ?? {};
    final conflicts = <FolderImportConflict>[];
    final previous = await _repository.listFolderSources(catalogBinding);
    final knownMaterials = {
      for (final material in await _materials.listMaterials())
        material.id: material,
    };
    final audioEntries = inventory
        .where((entry) => _isMedia(entry.relativePath))
        .toList();
    final subtitleEntries = inventory
        .where((entry) => _isSubtitle(entry.relativePath))
        .toList();
    final sidecarEntries = inventory
        .where((entry) => isLearningSidecar(entry.relativePath))
        .toList();
    final folders = libraryFolders;
    final folderIds = folders == null
        ? const <String, String>{}
        : await resolveFolderImportDestinations(
            repository: folders,
            choiceRepository: choiceRepo,
            choices: choices,
            bindingId: catalogBinding,
            relativePaths: inventory.map((entry) => entry.relativePath),
            sourceName: sourceFolderName,
            fallbackName: playlistTitle,
            materialTitles: {
              for (final material in knownMaterials.values)
                material.id: material.title,
            },
            conflicts: conflicts,
          );
    final originalTitles = await choiceRepo?.originalMaterialTitles() ?? {};
    final currentAudioPaths = audioEntries
        .map((entry) => entry.relativePath)
        .toSet();
    return _ReconciliationContext(
      catalogBinding: catalogBinding,
      choices: choices,
      conflicts: conflicts,
      previous: previous,
      previousByPath: {
        for (final record in previous) record.relativePath: record,
      },
      knownMaterials: knownMaterials,
      originalTitles: originalTitles,
      folderIds: folderIds,
      audioEntries: audioEntries,
      subtitleEntries: subtitleEntries,
      sidecarEntries: sidecarEntries,
      currentAudioPaths: currentAudioPaths,
      missingPrevious: previous
          .where(
            (record) =>
                record.present &&
                !currentAudioPaths.contains(record.relativePath),
          )
          .toList(),
      assignedMaterials: {
        for (final record in previous)
          if (currentAudioPaths.contains(record.relativePath))
            record.materialId,
      },
      onProgress: onProgress,
    );
  }

  Future<void> _reconcileMediaEntries(_ReconciliationContext ctx) async {
    final folders = libraryFolders;
    for (final entry in ctx.audioEntries) {
      final directory = p.posix.dirname(entry.relativePath);
      final folderId = ctx.folderIds[directory == '.' ? '' : directory];
      if (folders != null && folderId == null) continue;
      final oldAtPath = ctx.previousByPath[entry.relativePath];
      if (oldAtPath != null) {
        // The inventory proves source presence even when staging/import fails.
        await _repository.saveFolderSource(
          bindingId: ctx.catalogBinding,
          relativePath: entry.relativePath,
          materialId: oldAtPath.materialId,
          contentSha256: oldAtPath.contentSha256,
        );
      }
      if (entry.status == FolderEntryStatus.pendingDownload) {
        ctx.pending++;
        continue;
      }
      await _processAvailableMediaEntry(ctx, entry, oldAtPath, folderId);
    }
  }

  Future<void> _processAvailableMediaEntry(
    _ReconciliationContext ctx,
    FolderEntry entry,
    FolderSourceRecord? oldAtPath,
    String? folderId,
  ) async {
    File? stagedFile;
    try {
      final file = stagedFile = File.fromUri(
        await _gateway.stageFile(bindingId, entry.relativePath),
      );
      final contentHash = (await sha256.bind(file.openRead()).first).toString();
      final match = await _matchExistingMedia(
        ctx,
        entry,
        file,
        contentHash,
        oldAtPath,
        folderId,
      );
      if (match.skip) return;
      final material = match.material ?? await _importNewMedia(ctx, entry, file);
      ctx.assignedMaterials.add(material.id);
      ctx.materialByAudioPath[entry.relativePath] = material;
      await _recordMediaDestination(ctx, entry, material, contentHash, folderId);
    } catch (_) {
      ctx.failures++;
      ctx.markLastProgressFailed(entry.relativePath);
    } finally {
      await _deleteStaging(stagedFile);
    }
  }

  Future<_MediaMatch> _matchExistingMedia(
    _ReconciliationContext ctx,
    FolderEntry entry,
    File file,
    String contentHash,
    FolderSourceRecord? oldAtPath,
    String? folderId,
  ) async {
    if (oldAtPath != null) {
      final existing = ctx.knownMaterials[oldAtPath.materialId];
      // Hidden materials must not be recreated by a rescan of the same bytes.
      if (existing == null) return (material: null, skip: true);
      if (oldAtPath.contentSha256 == contentHash) {
        return (material: existing, skip: false);
      }
      return (
        material: await _replaceChangedMedia(
          ctx,
          entry,
          file,
          contentHash,
          existing,
        ),
        skip: false,
      );
    }
    final renamed = await _tryPlanRenameMatch(ctx, entry, contentHash);
    if (renamed.skip || renamed.material != null) return renamed;
    if (folderId != null && libraryFolders != null) {
      return _matchFolderMember(ctx, entry, contentHash, folderId);
    }
    return (material: null, skip: false);
  }

  Future<LearningMaterial> _replaceChangedMedia(
    _ReconciliationContext ctx,
    FolderEntry entry,
    File file,
    String contentHash,
    LearningMaterial existing,
  ) async {
    final progressIndex = ctx.beginProgress(entry.relativePath);
    final material = await _audioImporter.replaceAudioFromSource(
      _audioSource(ctx.catalogBinding, entry, file),
      materialId: existing.id,
      expectedSha256: contentHash,
      onProgress: (copied, total) => ctx.updateProgress(progressIndex, copied, total),
    );
    ctx.knownMaterials[material.id] = material;
    ctx.completeProgress(progressIndex);
    ctx.updated++;
    return material;
  }

  Future<_MediaMatch> _tryPlanRenameMatch(
    _ReconciliationContext ctx,
    FolderEntry entry,
    String contentHash,
  ) async {
    final candidates = ctx.missingPrevious
        .where((record) => record.contentSha256 == contentHash)
        .toList();
    if (candidates.length != 1 ||
        ctx.assignedMaterials.contains(candidates.single.materialId)) {
      return (material: null, skip: false);
    }
    final previous = candidates.single;
    final material = ctx.knownMaterials[previous.materialId];
    if (material == null) {
      await _repository.saveFolderSource(
        bindingId: ctx.catalogBinding,
        relativePath: entry.relativePath,
        materialId: previous.materialId,
        contentSha256: contentHash,
      );
      ctx.assignedMaterials.add(previous.materialId);
      return (material: null, skip: true);
    }
    ctx.renamed++;
    return (material: material, skip: false);
  }

  Future<_MediaMatch> _matchFolderMember(
    _ReconciliationContext ctx,
    FolderEntry entry,
    String contentHash,
    String folderId,
  ) async {
    final folders = libraryFolders!;
    final members = ctx.folderMembers[folderId] ??= await folders.materialIds(
      folderId,
    );
    final fileName = p.posix.basename(entry.relativePath);
    final stem = folderImportName(p.posix.basenameWithoutExtension(fileName));
    final mediaType = AudioFileType.fromName(fileName).mimeType;
    final sameName = <LearningMaterial>[];
    final exact = <LearningMaterial>[];
    for (final id in members) {
      final candidate = ctx.knownMaterials[id];
      if (candidate == null ||
          folderImportName(ctx.originalTitles[id] ?? candidate.title) != stem) {
        continue;
      }
      final asset = await _materials.audioAssetForMaterial(id);
      if (asset == null || asset.mediaType != mediaType) continue;
      sameName.add(candidate);
      if (asset.sha256 == contentHash && !ctx.assignedMaterials.contains(id)) {
        exact.add(candidate);
      }
    }
    final key = (relativePath: entry.relativePath, kind: 'media:$contentHash');
    final selection = ctx.choices[key];
    if (selection == FolderImportConflict.skipMedia) {
      return (material: null, skip: true);
    }
    if (selection == FolderImportConflict.importSeparately) {
      return (material: null, skip: false);
    }
    final explicitlySelected = exact.where((it) => it.id == selection).firstOrNull;
    if (explicitlySelected != null || exact.length == 1) {
      ctx.duplicates++;
      return (material: explicitlySelected ?? exact.single, skip: false);
    }
    if (sameName.isNotEmpty) {
      ctx.conflicts.add(_buildMediaConflict(ctx.catalogBinding, key, exact));
      return (material: null, skip: true);
    }
    return (material: null, skip: false);
  }

  FolderImportConflict _buildMediaConflict(
    String catalogBinding,
    _ConflictKey key,
    List<LearningMaterial> exact,
  ) => FolderImportConflict(
    bindingId: catalogBinding,
    key: key,
    options: {
      for (final (index, item) in exact.indexed)
        item.id:
            '沿用「${item.title}」（${index + 1}，${item.createdAt.toLocal().toString().split('.').first}）',
      FolderImportConflict.skipMedia: '保留現有教材，略過來源檔',
      FolderImportConflict.importSeparately: '另外匯入為新教材',
    },
  );

  Future<LearningMaterial> _importNewMedia(
    _ReconciliationContext ctx,
    FolderEntry entry,
    File file,
  ) async {
    final progressIndex = ctx.beginProgress(entry.relativePath);
    final result = await _audioImporter.importAudio(
      _audioSource(ctx.catalogBinding, entry, file),
      onProgress: (copied, total) => ctx.updateProgress(progressIndex, copied, total),
    );
    final material = result.material;
    ctx.knownMaterials[material.id] = material;
    ctx.completeProgress(progressIndex);
    if (result.wasDuplicate) {
      ctx.duplicates++;
    } else {
      ctx.imported++;
    }
    return material;
  }

  Future<void> _recordMediaDestination(
    _ReconciliationContext ctx,
    FolderEntry entry,
    LearningMaterial material,
    String contentHash,
    String? folderId,
  ) async {
    await _repository.saveFolderSource(
      bindingId: ctx.catalogBinding,
      relativePath: entry.relativePath,
      materialId: material.id,
      contentSha256: contentHash,
    );
    await _repository.addToFolderPlaylist(
      bindingId: ctx.catalogBinding,
      materialId: material.id,
      title: playlistTitle,
    );
    if (folderId != null) {
      await libraryFolders?.addMaterial(folderId, material.id);
    }
  }

  AudioImportSource _audioSource(
    String catalogBinding,
    FolderEntry entry,
    File file,
  ) => AudioImportSource(
    sourceKey: sha256
        .convert(utf8.encode('$catalogBinding\u0000${entry.relativePath}'))
        .toString(),
    name: p.basename(entry.relativePath),
    byteLength: entry.byteLength,
    openRead: file.openRead,
  );

  Future<void> _reconcileSubtitles(_ReconciliationContext ctx) async {
    for (final audioEntry in ctx.audioEntries) {
      final material = ctx.materialByAudioPath[audioEntry.relativePath];
      if (material == null) continue;
      final tracks = await _materials.listSubtitleTracks(material.id);
      final manualSelections = _manualSelections(tracks);
      final nearbySubtitles = ctx.subtitleEntries.where(
        (entry) =>
            p.dirname(entry.relativePath) == p.dirname(audioEntry.relativePath),
      );
      await _reconcileLabelledSubtitles(
        ctx,
        audioEntry,
        material,
        tracks,
        nearbySubtitles,
        manualSelections,
      );
      await _reconcileUnlabelledSubtitle(
        ctx,
        audioEntry,
        material,
        tracks,
        nearbySubtitles,
      );
    }
  }

  Map<SubtitleLanguage, String> _manualSelections(List<SubtitleTrack> tracks) {
    final selections = <SubtitleLanguage, String>{};
    for (final track in tracks) {
      if (track.selectionMode != SubtitleSelectionMode.manual ||
          !track.isSelected) {
        continue;
      }
      final language = _language(track.languageTag);
      if (language != null) selections[language] = track.sourceName;
    }
    return selections;
  }

  Future<void> _reconcileLabelledSubtitles(
    _ReconciliationContext ctx,
    FolderEntry audioEntry,
    LearningMaterial material,
    List<SubtitleTrack> tracks,
    Iterable<FolderEntry> nearbySubtitles,
    Map<SubtitleLanguage, String> manualSelections,
  ) async {
    final matches = _matcher.match(
      audioFileName: audioEntry.relativePath,
      subtitleFileNames: nearbySubtitles.map((entry) => entry.relativePath),
      manualSelections: manualSelections,
    );
    for (final language in SubtitleLanguage.values) {
      final match = matches[language]!;
      if (match.status == SubtitleMatchStatus.ambiguous) {
        ctx.ambiguousSubtitles++;
        continue;
      }
      final sourceName = match.selectedSourceName;
      if (sourceName == null) continue;
      final subtitleEntry = nearbySubtitles
          .where((entry) => p.basename(entry.relativePath) == sourceName)
          .firstOrNull;
      if (subtitleEntry == null) {
        if (match.status == SubtitleMatchStatus.manual) continue;
        continue;
      }
      if (subtitleEntry.status != FolderEntryStatus.available) {
        if (subtitleEntry.status == FolderEntryStatus.pendingDownload) {
          ctx.pending++;
        }
        continue;
      }
      await _importLabelledSubtitle(ctx, material, tracks, subtitleEntry, language);
    }
  }

  Future<void> _importLabelledSubtitle(
    _ReconciliationContext ctx,
    LearningMaterial material,
    List<SubtitleTrack> tracks,
    FolderEntry subtitleEntry,
    SubtitleLanguage language,
  ) async {
    File? stagedFile;
    try {
      stagedFile = File.fromUri(
        await _gateway.stageFile(bindingId, subtitleEntry.relativePath),
      );
      final bytes = await stagedFile.readAsBytes();
      final identical = tracks.any(
        (track) =>
            track.sourceName == p.basename(subtitleEntry.relativePath) &&
            _sameBytes(track.originalBytes, bytes),
      );
      if (identical) return;
      await _subtitleImporter.importBytes(
        ownerId: ownerId,
        materialId: material.id,
        languageTag: language == SubtitleLanguage.english ? 'en' : 'zh-TW',
        sourceName: subtitleEntry.relativePath,
        bytes: bytes,
        manual: false,
      );
      ctx.subtitlesImported++;
    } catch (_) {
      ctx.failures++;
    } finally {
      await _deleteStaging(stagedFile);
    }
  }

  Future<void> _reconcileUnlabelledSubtitle(
    _ReconciliationContext ctx,
    FolderEntry audioEntry,
    LearningMaterial material,
    List<SubtitleTrack> tracks,
    Iterable<FolderEntry> nearbySubtitles,
  ) async {
    final unlabelledMatches = _matcher.matchUnlabelled(
      audioFileName: audioEntry.relativePath,
      subtitleFileNames: nearbySubtitles.map((entry) => entry.relativePath),
    );
    if (unlabelledMatches.length > 1) {
      ctx.ambiguousSubtitles++;
      return;
    }
    if (unlabelledMatches.isEmpty) return;
    final name = unlabelledMatches.single;
    final entry = nearbySubtitles
        .where((it) => p.basename(it.relativePath) == name)
        .firstOrNull;
    if (entry == null || entry.status != FolderEntryStatus.available) {
      if (entry?.status == FolderEntryStatus.pendingDownload) ctx.pending++;
      return;
    }
    File? stagedFile;
    try {
      stagedFile = File.fromUri(
        await _gateway.stageFile(bindingId, entry.relativePath),
      );
      final bytes = await stagedFile.readAsBytes();
      if (tracks.any(
        (track) =>
            _hasSourceName(track, name) &&
            _sameBytes(track.originalBytes, bytes),
      )) {
        return;
      }
      final imported = await _subtitleImporter.importAutoDetectedBytes(
        ownerId: ownerId,
        materialId: material.id,
        sourceName: entry.relativePath,
        bytes: bytes,
        manual: false,
      );
      ctx.subtitlesImported += imported.length;
    } catch (_) {
      ctx.failures++;
    } finally {
      await _deleteStaging(stagedFile);
    }
  }

  Future<void> _reconcileLearningSidecars(_ReconciliationContext ctx) async {
    final targets = <LearningSidecarTarget>[
      for (final entry in ctx.materialByAudioPath.entries)
        (materialId: entry.value.id, mediaPath: entry.key),
    ];
    for (final entry in ctx.sidecarEntries) {
      if (entry.status == FolderEntryStatus.pendingDownload) {
        ctx.pending++;
        continue;
      }
      final duplicateNames = ctx.sidecarEntries
          .where(
            (other) =>
                other.relativePath.toLowerCase() ==
                entry.relativePath.toLowerCase(),
          )
          .length;
      final id = matchLearningSidecar(entry.relativePath, targets);
      if (id == null || duplicateNames != 1) {
        ctx.unmatchedLearning++;
        continue;
      }
      await _importSidecarEntry(ctx, entry, id);
    }
  }

  Future<void> _importSidecarEntry(
    _ReconciliationContext ctx,
    FolderEntry entry,
    String materialId,
  ) async {
    final importer = learningImporter;
    if (importer == null) {
      ctx.learningFailures++;
      return;
    }
    File? staged;
    try {
      if (entry.byteLength != null && entry.byteLength! > maxLearningBytes) {
        throw const FormatException('learning payload too large');
      }
      staged = File.fromUri(
        await _gateway.stageFile(bindingId, entry.relativePath),
      );
      await importer.importForMaterial(
        materialId: materialId,
        sourceName: entry.relativePath,
        bytes: staged.openRead(),
        byteLength: await staged.length(),
      );
      ctx.importedLearning++;
    } catch (_) {
      ctx.learningFailures++;
    } finally {
      await _deleteStaging(staged);
    }
  }

  // Preserve every source SRT independently of whether it matched a media
  // item or could be parsed into a subtitle track. This keeps the complete
  // directory tree portable to another device.
  Future<void> _reconcileStandaloneSubtitles(_ReconciliationContext ctx) async {
    for (final entry in ctx.subtitleEntries) {
      if (entry.status == FolderEntryStatus.pendingDownload) {
        ctx.pending++;
        continue;
      }
      File? stagedFile;
      try {
        stagedFile = File.fromUri(
          await _gateway.stageFile(bindingId, entry.relativePath),
        );
        final bytes = await stagedFile.readAsBytes();
        await _standaloneSubtitles.importFolderSubtitle(
          bindingId: ctx.catalogBinding,
          relativePath: entry.relativePath,
          bytes: bytes,
          sha256: sha256.convert(bytes).toString(),
          nowMs: DateTime.now().millisecondsSinceEpoch,
        );
      } catch (_) {
        ctx.failures++;
      } finally {
        await _deleteStaging(stagedFile);
      }
    }
  }

  Future<void> _finalizeMissingSources(
    _ReconciliationContext ctx,
    List<FolderEntry> inventory,
  ) async {
    await _repository.finishFolderScan(
      bindingId: ctx.catalogBinding,
      inventoryPaths: inventory.map((entry) => entry.relativePath).toSet(),
    );
  }

  Future<void> _deleteStaging(File? file) async {
    try {
      await file?.delete();
    } on FileSystemException {
      // Staging cleanup must not undo a committed import.
    }
  }

  SubtitleLanguage? _language(String tag) {
    final lower = tag.toLowerCase();
    if (lower.startsWith('en')) return SubtitleLanguage.english;
    if (lower.startsWith('zh')) return SubtitleLanguage.chinese;
    return null;
  }

  bool _isMedia(String path) =>
      const {'.m4a', '.mp3', '.webm'}.contains(p.extension(path).toLowerCase());
  bool _isSubtitle(String path) => p.extension(path).toLowerCase() == '.srt';
  bool _sameBytes(List<int> left, List<int> right) {
    if (left.length != right.length) return false;
    for (var i = 0; i < left.length; i++) {
      if (left[i] != right[i]) return false;
    }
    return true;
  }

  bool _hasSourceName(SubtitleTrack track, String fileName) =>
      track.sourceName == fileName ||
      track.sourceName.startsWith('$fileName · ');
}

final class _ReconciliationContext {
  _ReconciliationContext({
    required this.catalogBinding,
    required this.choices,
    required this.conflicts,
    required this.previous,
    required this.previousByPath,
    required this.knownMaterials,
    required this.originalTitles,
    required this.folderIds,
    required this.audioEntries,
    required this.subtitleEntries,
    required this.sidecarEntries,
    required this.currentAudioPaths,
    required this.missingPrevious,
    required this.assignedMaterials,
    required this.onProgress,
  });

  final String catalogBinding;
  final Map<_ConflictKey, String> choices;
  final List<FolderImportConflict> conflicts;
  final List<FolderSourceRecord> previous;
  final Map<String, FolderSourceRecord> previousByPath;
  final Map<String, LearningMaterial> knownMaterials;
  final Map<String, String> originalTitles;
  final Map<String, String> folderIds;
  final List<FolderEntry> audioEntries;
  final List<FolderEntry> subtitleEntries;
  final List<FolderEntry> sidecarEntries;
  final Set<String> currentAudioPaths;
  final List<FolderSourceRecord> missingPrevious;
  final Set<String> assignedMaterials;
  final FolderImportProgressCallback? onProgress;

  final Map<String, Set<String>> folderMembers = {};
  final Map<String, LearningMaterial> materialByAudioPath = {};
  final List<MediaFileImportProgress> importProgress = [];

  int imported = 0;
  int updated = 0;
  int renamed = 0;
  int duplicates = 0;
  int subtitlesImported = 0;
  int ambiguousSubtitles = 0;
  int importedLearning = 0;
  int unmatchedLearning = 0;
  int learningFailures = 0;
  int pending = 0;
  int failures = 0;

  void _publishProgress() => onProgress?.call(List.unmodifiable(importProgress));

  int beginProgress(String sourceName) {
    final index = importProgress.length;
    importProgress.add(
      MediaFileImportProgress(
        sourceName: sourceName,
        status: MediaFileImportStatus.importing,
      ),
    );
    _publishProgress();
    return index;
  }

  void updateProgress(int index, int copied, int? total) {
    importProgress[index] = importProgress[index].copyWith(
      bytesCopied: copied,
      totalBytes: total,
      status: MediaFileImportStatus.importing,
    );
    _publishProgress();
  }

  void completeProgress(int index) {
    importProgress[index] = importProgress[index].copyWith(
      status: MediaFileImportStatus.completed,
    );
    _publishProgress();
  }

  void markLastProgressFailed(String sourceName) {
    if (importProgress.isNotEmpty &&
        importProgress.last.sourceName == sourceName &&
        importProgress.last.status != MediaFileImportStatus.completed) {
      importProgress[importProgress.length - 1] = importProgress.last.copyWith(
        status: MediaFileImportStatus.failed,
      );
      _publishProgress();
    }
  }

  FolderReconciliationResult toResult() => FolderReconciliationResult(
    importedAudio: imported,
    updatedAudio: updated,
    renamedAudio: renamed,
    duplicateAudio: duplicates,
    importedSubtitles: subtitlesImported,
    importedLearning: importedLearning,
    unmatchedLearning: unmatchedLearning,
    learningFailures: learningFailures,
    pendingDownload: pending,
    ambiguousSubtitles: ambiguousSubtitles,
    failures: failures,
    conflicts: List.unmodifiable(conflicts),
    missingSourceEntries: missingPrevious.length,
  );
}

final class FolderReconciliationResult {
  const FolderReconciliationResult({
    required this.importedAudio,
    this.updatedAudio = 0,
    required this.renamedAudio,
    required this.duplicateAudio,
    required this.importedSubtitles,
    required this.pendingDownload,
    required this.ambiguousSubtitles,
    required this.failures,
    required this.missingSourceEntries,
    this.conflicts = const [],
    this.importedLearning = 0,
    this.unmatchedLearning = 0,
    this.learningFailures = 0,
  });

  final int importedAudio;
  final int updatedAudio;
  final int renamedAudio;
  final int duplicateAudio;
  final int importedSubtitles;
  final int importedLearning, unmatchedLearning, learningFailures;
  final int pendingDownload;
  final int ambiguousSubtitles;
  final int failures;
  final int missingSourceEntries;
  final List<FolderImportConflict> conflicts;
}
