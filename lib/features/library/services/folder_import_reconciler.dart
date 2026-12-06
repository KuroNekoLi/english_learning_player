import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

import '../../../core/files/audio_file_type.dart';
import '../../../core/platform/folder_access_gateway.dart';
import '../../subtitles/domain/subtitle_filename_matcher.dart';
import '../../learning_content/services/learning_sidecar_importer.dart';
import '../../learning_content/domain/learning_document.dart';
import '../../subtitles/domain/subtitle_models.dart';
import '../../subtitles/standalone_subtitle_file_repository.dart';
import '../../subtitles/services/subtitle_import_service.dart';
import '../domain/audio_import_source.dart';
import '../domain/folder_import_choice.dart';
import '../library_folder_repository.dart';
import '../material_repository.dart';
import 'audio_import_service.dart';
import 'folder_import_destinations.dart';
import 'media_selection_import_service.dart';

typedef FolderImportProgressCallback = void Function(
  List<MediaFileImportProgress> progress,
);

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
    final choiceRepository = this.choiceRepository;
    final catalogBinding = sourceIdentity == null || choiceRepository == null
        ? bindingId
        : await choiceRepository.resolveBinding(bindingId, sourceIdentity);
    final choices = await choiceRepository?.choices(catalogBinding) ?? {};
    final conflicts = <FolderImportConflict>[];
    final previous = await _repository.listFolderSources(catalogBinding);
    final knownMaterials = {
      for (final material in await _materials.listMaterials())
        material.id: material,
    };
    final previousByPath = {
      for (final record in previous) record.relativePath: record,
    };
    final audioEntries = inventory
        .where((entry) => _isMedia(entry.relativePath))
        .toList();
    final subtitleEntries = inventory
        .where((entry) => _isSubtitle(entry.relativePath))
        .toList();
    final folders = libraryFolders;
    final folderIds = folders == null
        ? const <String, String>{}
        : await resolveFolderImportDestinations(
            repository: folders,
            choiceRepository: choiceRepository,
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
    final originalTitles =
        await choiceRepository?.originalMaterialTitles() ?? {};
    final folderMembers = <String, Set<String>>{};
    final currentAudioPaths = audioEntries
        .map((entry) => entry.relativePath)
        .toSet();
    final missingPrevious = previous
        .where(
          (record) =>
              record.present &&
              !currentAudioPaths.contains(record.relativePath),
        )
        .toList();

    final assignedMaterials = {
      for (final record in previous)
        if (currentAudioPaths.contains(record.relativePath)) record.materialId,
    };
    var imported = 0;
    var updated = 0;
    var renamed = 0;
    var duplicates = 0;
    var pending = 0;
    var failures = 0;
    final materialByAudioPath = <String, LearningMaterial>{};
    final importProgress = <MediaFileImportProgress>[];
    void publishProgress() =>
        onProgress?.call(List.unmodifiable(importProgress));

    for (final entry in audioEntries) {
      final directory = p.posix.dirname(entry.relativePath);
      final folderId = folderIds[directory == '.' ? '' : directory];
      if (folders != null && folderId == null) continue;
      final oldAtPath = previousByPath[entry.relativePath];
      if (oldAtPath != null) {
        // The inventory proves source presence even when staging/import fails.
        await _repository.saveFolderSource(
          bindingId: catalogBinding,
          relativePath: entry.relativePath,
          materialId: oldAtPath.materialId,
          contentSha256: oldAtPath.contentSha256,
        );
      }
      if (entry.status == FolderEntryStatus.pendingDownload) {
        pending++;
        continue;
      }
      File? stagedFile;
      try {
        final file = stagedFile = File.fromUri(
          await _gateway.stageFile(bindingId, entry.relativePath),
        );
        final digest = await sha256.bind(file.openRead()).first;
        final contentHash = digest.toString();
        LearningMaterial? material;
        if (oldAtPath != null && oldAtPath.contentSha256 == contentHash) {
          material = knownMaterials[oldAtPath.materialId];
          // Existing source rows reference a material in this account. A
          // hidden material must not be recreated by a rescan of the same bytes.
          if (material == null) continue;
        }
        if (oldAtPath != null && oldAtPath.contentSha256 != contentHash) {
          final existingMaterial = knownMaterials[oldAtPath.materialId];
          if (existingMaterial == null) continue;
          final progressIndex = importProgress.length;
          importProgress.add(
            MediaFileImportProgress(
              sourceName: entry.relativePath,
              status: MediaFileImportStatus.importing,
            ),
          );
          publishProgress();
          material = await _audioImporter.replaceAudioFromSource(
            AudioImportSource(
              sourceKey: sha256
                  .convert(
                    utf8.encode('$catalogBinding\u0000${entry.relativePath}'),
                  )
                  .toString(),
              name: p.basename(entry.relativePath),
              byteLength: entry.byteLength,
              openRead: file.openRead,
            ),
            materialId: existingMaterial.id,
            expectedSha256: contentHash,
            onProgress: (bytesCopied, totalBytes) {
              importProgress[progressIndex] = importProgress[progressIndex]
                  .copyWith(
                    bytesCopied: bytesCopied,
                    totalBytes: totalBytes,
                    status: MediaFileImportStatus.importing,
                  );
              publishProgress();
            },
          );
          knownMaterials[material.id] = material;
          importProgress[progressIndex] = importProgress[progressIndex]
              .copyWith(status: MediaFileImportStatus.completed);
          publishProgress();
          updated++;
        }
        if (material == null && oldAtPath == null) {
          final renameCandidates = missingPrevious
              .where((record) => record.contentSha256 == contentHash)
              .toList();
          if (renameCandidates.length == 1 &&
              !assignedMaterials.contains(renameCandidates.single.materialId)) {
            final previous = renameCandidates.single;
            material = knownMaterials[previous.materialId];
            if (material == null) {
              await _repository.saveFolderSource(
                bindingId: catalogBinding,
                relativePath: entry.relativePath,
                materialId: previous.materialId,
                contentSha256: contentHash,
              );
              assignedMaterials.add(previous.materialId);
              continue;
            }
            renamed++;
          }
        }
        if (material == null && folderId != null && folders != null) {
          final members = folderMembers[folderId] ??= await folders.materialIds(
            folderId,
          );
          final fileName = p.posix.basename(entry.relativePath);
          final stem = folderImportName(
            p.posix.basenameWithoutExtension(fileName),
          );
          final mediaType = AudioFileType.fromName(fileName).mimeType;
          final sameName = <LearningMaterial>[];
          final exact = <LearningMaterial>[];
          for (final id in members) {
            final candidate = knownMaterials[id];
            if (candidate == null ||
                (id != oldAtPath?.materialId &&
                    folderImportName(originalTitles[id] ?? candidate.title) !=
                        stem)) {
              continue;
            }
            final asset = await _materials.audioAssetForMaterial(id);
            if (asset == null || asset.mediaType != mediaType) continue;
            sameName.add(candidate);
            if (asset.sha256 == contentHash &&
                !assignedMaterials.contains(id)) {
              exact.add(candidate);
            }
          }
          final key = (
            relativePath: entry.relativePath,
            kind: 'media:$contentHash',
          );
          final selection = choices[key];
          if (selection == FolderImportConflict.skipMedia) continue;
          if (selection != FolderImportConflict.importSeparately) {
            final explicitlySelected = exact
                .where((it) => it.id == selection)
                .firstOrNull;
            if (explicitlySelected != null || exact.length == 1) {
              material = explicitlySelected ?? exact.single;
              duplicates++;
            } else if (sameName.isNotEmpty) {
              conflicts.add(
                FolderImportConflict(
                  bindingId: catalogBinding,
                  key: key,
                  options: {
                    for (final (index, item) in exact.indexed)
                      item.id:
                          '沿用「${item.title}」（${index + 1}，${item.createdAt.toLocal().toString().split('.').first}）',
                    FolderImportConflict.skipMedia: '保留現有教材，略過來源檔',
                    FolderImportConflict.importSeparately: '另外匯入為新教材',
                  },
                ),
              );
              continue;
            }
          }
        }
        if (material == null) {
          final progressIndex = importProgress.length;
          importProgress.add(
            MediaFileImportProgress(
              sourceName: entry.relativePath,
              status: MediaFileImportStatus.importing,
            ),
          );
          publishProgress();
          final result = await _audioImporter.importAudio(
            AudioImportSource(
              sourceKey: sha256
                  .convert(
                    utf8.encode('$catalogBinding\u0000${entry.relativePath}'),
                  )
                  .toString(),
              name: p.basename(entry.relativePath),
              byteLength: entry.byteLength,
              openRead: file.openRead,
            ),
            onProgress: (bytesCopied, totalBytes) {
              importProgress[progressIndex] = importProgress[progressIndex]
                  .copyWith(
                    bytesCopied: bytesCopied,
                    totalBytes: totalBytes,
                    status: MediaFileImportStatus.importing,
                  );
              publishProgress();
            },
          );
          material = result.material;
          knownMaterials[material.id] = material;
          importProgress[progressIndex] = importProgress[progressIndex]
              .copyWith(status: MediaFileImportStatus.completed);
          publishProgress();
          if (result.wasDuplicate) {
            duplicates++;
          } else {
            imported++;
          }
        }
        assignedMaterials.add(material.id);
        materialByAudioPath[entry.relativePath] = material;
        await _repository.saveFolderSource(
          bindingId: catalogBinding,
          relativePath: entry.relativePath,
          materialId: material.id,
          contentSha256: contentHash,
        );
        await _repository.addToFolderPlaylist(
          bindingId: catalogBinding,
          materialId: material.id,
          title: playlistTitle,
        );
        if (folderId != null) {
          await folders?.addMaterial(folderId, material.id);
        }
      } catch (_) {
        failures++;
        if (importProgress.isNotEmpty &&
            importProgress.last.sourceName == entry.relativePath &&
            importProgress.last.status != MediaFileImportStatus.completed) {
          importProgress[importProgress.length - 1] = importProgress.last
              .copyWith(status: MediaFileImportStatus.failed);
          publishProgress();
        }
      } finally {
        await _deleteStaging(stagedFile);
      }
    }

    var subtitlesImported = 0;
    var ambiguousSubtitles = 0;
    for (final audioEntry in audioEntries) {
      final material = materialByAudioPath[audioEntry.relativePath];
      if (material == null) continue;
      final tracks = await _materials.listSubtitleTracks(material.id);
      final manualSelections = <SubtitleLanguage, String>{};
      for (final track in tracks) {
        if (track.selectionMode != SubtitleSelectionMode.manual ||
            !track.isSelected) {
          continue;
        }
        final language = _language(track.languageTag);
        if (language != null) manualSelections[language] = track.sourceName;
      }
      final nearbySubtitles = subtitleEntries.where(
        (entry) =>
            p.dirname(entry.relativePath) == p.dirname(audioEntry.relativePath),
      );
      final matches = _matcher.match(
        audioFileName: audioEntry.relativePath,
        subtitleFileNames: nearbySubtitles.map((entry) => entry.relativePath),
        manualSelections: manualSelections,
      );
      for (final language in SubtitleLanguage.values) {
        final match = matches[language]!;
        if (match.status == SubtitleMatchStatus.ambiguous) {
          ambiguousSubtitles++;
          continue;
        }
        final sourceName = match.selectedSourceName;
        if (sourceName == null ||
            (match.status == SubtitleMatchStatus.manual &&
                !nearbySubtitles.any(
                  (entry) => p.basename(entry.relativePath) == sourceName,
                ))) {
          continue;
        }
        final subtitleEntry = nearbySubtitles
            .where((entry) => p.basename(entry.relativePath) == sourceName)
            .firstOrNull;
        if (subtitleEntry == null ||
            subtitleEntry.status != FolderEntryStatus.available) {
          if (subtitleEntry?.status == FolderEntryStatus.pendingDownload) {
            pending++;
          }
          continue;
        }
        File? stagedFile;
        try {
          final staged = await _gateway.stageFile(
            bindingId,
            subtitleEntry.relativePath,
          );
          final file = stagedFile = File.fromUri(staged);
          final bytes = await file.readAsBytes();
          final languageTag = language == SubtitleLanguage.english
              ? 'en'
              : 'zh-TW';
          final identical = tracks.any(
            (track) =>
                track.sourceName == p.basename(subtitleEntry.relativePath) &&
                _sameBytes(track.originalBytes, bytes),
          );
          if (identical) continue;
          await _subtitleImporter.importBytes(
            ownerId: ownerId,
            materialId: material.id,
            languageTag: languageTag,
            sourceName: subtitleEntry.relativePath,
            bytes: bytes,
            manual: false,
          );
          subtitlesImported++;
        } catch (_) {
          failures++;
        } finally {
          await _deleteStaging(stagedFile);
        }
      }

      final unlabelledMatches = _matcher.matchUnlabelled(
        audioFileName: audioEntry.relativePath,
        subtitleFileNames: nearbySubtitles.map((entry) => entry.relativePath),
      );
      if (unlabelledMatches.length > 1) {
        ambiguousSubtitles++;
        continue;
      }
      if (unlabelledMatches.isEmpty) continue;

      final unlabelledName = unlabelledMatches.single;
      final unlabelledEntry = nearbySubtitles
          .where((entry) => p.basename(entry.relativePath) == unlabelledName)
          .firstOrNull;
      if (unlabelledEntry == null ||
          unlabelledEntry.status != FolderEntryStatus.available) {
        if (unlabelledEntry?.status == FolderEntryStatus.pendingDownload) {
          pending++;
        }
        continue;
      }

      File? stagedFile;
      try {
        final staged = await _gateway.stageFile(
          bindingId,
          unlabelledEntry.relativePath,
        );
        final file = stagedFile = File.fromUri(staged);
        final bytes = await file.readAsBytes();
        if (tracks.any(
          (track) =>
              _hasSourceName(track, unlabelledName) &&
              _sameBytes(track.originalBytes, bytes),
        )) {
          continue;
        }
        final imported = await _subtitleImporter.importAutoDetectedBytes(
          ownerId: ownerId,
          materialId: material.id,
          sourceName: unlabelledEntry.relativePath,
          bytes: bytes,
          manual: false,
        );
        subtitlesImported += imported.length;
      } catch (_) {
        failures++;
      } finally {
        await _deleteStaging(stagedFile);
      }
    }

    // Sidecars are considered only after all subtitle tracks have been saved.
    var importedLearning = 0, unmatchedLearning = 0, learningFailures = 0;
    final sidecars = inventory
        .where((entry) => isLearningSidecar(entry.relativePath))
        .toList();
    final learningTargets = <LearningSidecarTarget>[
      for (final entry in materialByAudioPath.entries)
        (materialId: entry.value.id, mediaPath: entry.key),
    ];
    for (final entry in sidecars) {
      if (entry.status == FolderEntryStatus.pendingDownload) {
        pending++;
        continue;
      }
      final id = matchLearningSidecar(entry.relativePath, learningTargets);
      if (id == null ||
          sidecars
                  .where(
                    (other) =>
                        other.relativePath.toLowerCase() ==
                        entry.relativePath.toLowerCase(),
                  )
                  .length !=
              1) {
        unmatchedLearning++;
        continue;
      }
      final importer = learningImporter;
      if (importer == null) {
        learningFailures++;
        continue;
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
          materialId: id,
          sourceName: entry.relativePath,
          bytes: staged.openRead(),
          byteLength: await staged.length(),
        );
        importedLearning++;
      } catch (_) {
        learningFailures++;
      } finally {
        await _deleteStaging(staged);
      }
    }

    // Preserve every source SRT independently of whether it matched a media
    // item or could be parsed into a subtitle track. This keeps the complete
    // directory tree portable to another device.
    for (final entry in subtitleEntries) {
      if (entry.status == FolderEntryStatus.pendingDownload) {
        pending++;
        continue;
      }
      File? stagedFile;
      try {
        final staged = await _gateway.stageFile(bindingId, entry.relativePath);
        final file = stagedFile = File.fromUri(staged);
        final bytes = await file.readAsBytes();
        await _standaloneSubtitles.importFolderSubtitle(
          bindingId: catalogBinding,
          relativePath: entry.relativePath,
          bytes: bytes,
          sha256: sha256.convert(bytes).toString(),
          nowMs: DateTime.now().millisecondsSinceEpoch,
        );
      } catch (_) {
        failures++;
      } finally {
        await _deleteStaging(stagedFile);
      }
    }

    await _repository.finishFolderScan(
      bindingId: catalogBinding,
      inventoryPaths: inventory.map((entry) => entry.relativePath).toSet(),
    );

    return FolderReconciliationResult(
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
      missingSourceEntries: previous
          .where(
            (record) =>
                record.present &&
                !currentAudioPaths.contains(record.relativePath),
          )
          .length,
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
