import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/db/account_database_providers.dart';
import '../../core/account/account_scope_providers.dart';
import '../../core/platform/folder_access_gateway.dart';
import '../../core/platform/folder_access_gateway_provider.dart';
import '../subtitles/services/subtitle_import_service.dart';
import '../learning_content/services/learning_sidecar_importer.dart';
import '../learning_content/data/sqlite_learning_content_repository.dart';
import '../subtitles/subtitle_dependencies.dart';
import 'data/sqlite_folder_import_choices.dart';
import 'domain/folder_import_choice.dart';
import 'domain/material_repository.dart';
import 'services/folder_import_reconciler.dart';
import 'services/media_selection_import_service.dart';
import 'library_dependencies.dart';
import 'library_folder_view_model.dart';
import 'library_view_model.dart';

const macFolderBindingId = 'primary-icloud-source';

String folderBindingForAccount(AccountScope scope) =>
    scope.ownerId == 'local-default'
    ? macFolderBindingId
    : '$macFolderBindingId-${scope.storageKey}';

final folderImportChoiceRepositoryProvider =
    FutureProvider<FolderImportChoiceRepository>((ref) async {
      final scope = ref.watch(accountScopeProvider);
      final database = await ref.watch(localDatabaseProvider.future);
      return SqliteFolderImportChoices(scope, database);
    });

final reconcileFolderInventoryProvider =
    Provider<
      Future<FolderReconciliationResult> Function(String, List<FolderEntry>)
    >(
      (ref) => (bindingId, entries) async {
        final gateway = ref.read(folderAccessGatewayProvider);
        final scope = ref.read(accountScopeProvider);
        if (bindingId != folderBindingForAccount(scope)) {
          throw StateError('Folder inventory belongs to another account.');
        }
        return ref.read(materialImportGateProvider).importing(() async {
          if (!ref.mounted ||
              ref.read(accountScopeProvider).ownerId != scope.ownerId ||
              ref.read(accountScopeProvider).cloudUid != scope.cloudUid) {
            throw StateError('Folder inventory belongs to another account.');
          }
          final materials = ref.read(materialRepositoryProvider.future);
          final importer = ref.read(audioImportServiceProvider.future);
          final libraryFolders = ref.read(
            libraryFolderRepositoryProvider.future,
          );
          final choices = ref.read(folderImportChoiceRepositoryProvider.future);
          final source = ref.read(folderSourceViewModelProvider);
          final repository = await materials;
          final learning =
              entries.any((entry) => isLearningSidecar(entry.relativePath))
              ? LearningSidecarImporter(
                  SqliteLearningContentRepository(
                    scope: scope,
                    database: await ref.read(localDatabaseProvider.future),
                    isCurrent: () =>
                        ref.mounted &&
                        ref.read(accountScopeProvider).ownerId ==
                            scope.ownerId &&
                        ref.read(accountScopeProvider).cloudUid ==
                            scope.cloudUid,
                  ),
                )
              : null;
          return FolderImportReconciler(
            gateway: gateway,
            repository: repository as FolderReconciliationRepository,
            materials: repository,
            audioImporter: await importer,
            subtitleImporter: SubtitleImportService(repository: repository),
            standaloneSubtitles: await ref.read(
              standaloneSubtitleFileRepositoryProvider.future,
            ),
            learningImporter: learning,
            ownerId: scope.ownerId,
            bindingId: bindingId,
            libraryFolders: await libraryFolders,
            choiceRepository: await choices,
          ).reconcileInventory(
            entries,
            sourceFolderName: source.displayLabel == '已授權資料夾'
                ? null
                : source.displayLabel,
            sourceIdentity: source.sourceIdentity,
            onProgress: (progress) {
              if (ref.mounted &&
                  bindingId ==
                      folderBindingForAccount(ref.read(accountScopeProvider))) {
                ref
                    .read(folderSourceViewModelProvider.notifier)
                    .updateImportProgress(progress);
              }
            },
          );
        });
      },
    );

final folderSourceViewModelProvider =
    NotifierProvider<FolderSourceViewModel, FolderSourceState>(
      FolderSourceViewModel.new,
    );

final class FolderSourceState {
  const FolderSourceState({
    this.grantStatus = GrantStatus.missing,
    this.displayLabel,
    this.sourceIdentity,
    this.entries = const [],
    this.isBusy = false,
    this.error,
    this.reconciliationSummary,
    this.importProgress = const [],
    this.conflicts = const [],
  });

  final GrantStatus grantStatus;
  final String? displayLabel;
  final String? sourceIdentity;
  final List<FolderEntry> entries;
  final bool isBusy;
  final String? error;
  final String? reconciliationSummary;
  final List<MediaFileImportProgress> importProgress;
  final List<FolderImportConflict> conflicts;

  int get availableCount => entries
      .where((entry) => entry.status == FolderEntryStatus.available)
      .length;
  int get pendingCount => entries
      .where((entry) => entry.status == FolderEntryStatus.pendingDownload)
      .length;

  FolderSourceState copyWith({
    GrantStatus? grantStatus,
    String? displayLabel,
    String? sourceIdentity,
    List<FolderEntry>? entries,
    bool? isBusy,
    String? error,
    bool clearError = false,
    String? reconciliationSummary,
    bool clearSummary = false,
    List<MediaFileImportProgress>? importProgress,
    bool clearImportProgress = false,
    List<FolderImportConflict>? conflicts,
  }) => FolderSourceState(
    grantStatus: grantStatus ?? this.grantStatus,
    displayLabel: displayLabel ?? this.displayLabel,
    sourceIdentity: sourceIdentity ?? this.sourceIdentity,
    entries: entries ?? this.entries,
    isBusy: isBusy ?? this.isBusy,
    error: clearError ? null : error ?? this.error,
    reconciliationSummary:
        reconciliationSummary ??
        (clearSummary ? null : this.reconciliationSummary),
    importProgress: clearImportProgress
        ? const []
        : importProgress ?? this.importProgress,
    conflicts: conflicts ?? this.conflicts,
  );
}

final class FolderSourceViewModel extends Notifier<FolderSourceState> {
  late FolderAccessGateway _gateway;
  StreamSubscription<void>? _watchSubscription;
  Timer? _rescanTimer;
  Timer? _periodicScan;
  late String _bindingId;
  Future<void>? _refreshing;
  bool _rescanRequested = false;
  bool _showScanProgress = false;
  bool _disconnecting = false;
  bool _pickingSource = false;
  DateTime? _lastAutomaticScan;

  @override
  FolderSourceState build() {
    _gateway = ref.watch(folderAccessGatewayProvider);
    final scope = ref.watch(accountScopeProvider);
    _bindingId = folderBindingForAccount(scope);
    ref.onDispose(() {
      _rescanTimer?.cancel();
      _periodicScan?.cancel();
      unawaited(_watchSubscription?.cancel());
    });
    unawaited(_restore(_bindingId));
    return const FolderSourceState(isBusy: true);
  }

  Future<void> connect() async {
    if (_pickingSource || _disconnecting) return;
    final binding = _bindingId;
    _pickingSource = true;
    _rescanRequested = false;
    state = state.copyWith(isBusy: true, clearError: true);
    try {
      await _refreshing;
      if (!_ownsBinding(binding) || _disconnecting) return;
      final folder = await _gateway.pickFolder(binding);
      if (!_ownsBinding(binding)) return;
      if (folder == null) {
        state = state.copyWith(isBusy: false);
        return;
      }
      state = state.copyWith(
        grantStatus: GrantStatus.valid,
        displayLabel: folder.displayLabel,
        conflicts: const [],
      );
      await _startWatching(binding);
      _pickingSource = false;
      if (_ownsBinding(binding)) await refresh();
    } on FolderAccessException catch (error) {
      if (!_ownsBinding(binding)) return;
      state = state.copyWith(isBusy: false, error: _message(error.failure));
    } catch (_) {
      if (!_ownsBinding(binding)) return;
      state = state.copyWith(isBusy: false, error: '無法授權資料夾');
    } finally {
      _pickingSource = false;
    }
  }

  Future<void> resolveConflict(
    FolderImportConflict conflict,
    String selection,
  ) async {
    final binding = _bindingId;
    if (_pickingSource ||
        _disconnecting ||
        !state.conflicts.contains(conflict) ||
        !conflict.options.containsKey(selection)) {
      return;
    }
    try {
      final repository = await ref.read(
        folderImportChoiceRepositoryProvider.future,
      );
      if (!_ownsBinding(binding) || !state.conflicts.contains(conflict)) return;
      await repository.remember(conflict.bindingId, conflict.key, selection);
      if (_ownsBinding(binding)) await refresh();
    } catch (_) {
      if (_ownsBinding(binding)) {
        state = state.copyWith(error: '無法儲存匯入選擇，請稍後重試');
      }
    }
  }

  Future<void> refresh({bool showProgress = true}) {
    if (!ref.mounted || _disconnecting || _pickingSource) return Future.value();
    if (!showProgress) {
      final now = DateTime.now();
      final lastScan = _lastAutomaticScan;
      _showScanProgress =
          _showScanProgress ||
          lastScan == null ||
          now.difference(lastScan) >= const Duration(seconds: 3);
      _lastAutomaticScan = now;
    }
    _rescanRequested = true;
    _showScanProgress = _showScanProgress || showProgress;
    return _refreshing ??= _drainScans().whenComplete(() => _refreshing = null);
  }

  void updateImportProgress(List<MediaFileImportProgress> progress) {
    if (ref.mounted && !_disconnecting) {
      state = state.copyWith(importProgress: progress);
    }
  }

  Future<void> _drainScans() async {
    while (_rescanRequested && !_disconnecting && ref.mounted) {
      _rescanRequested = false;
      final showProgress = _showScanProgress;
      _showScanProgress = false;
      if (showProgress) state = state.copyWith(isBusy: true, clearError: true);
      await _refresh(showProgress: showProgress);
    }
  }

  Future<void> disconnect() async {
    if (_disconnecting) return;
    final binding = _bindingId;
    final gateway = _gateway;
    _disconnecting = true;
    _rescanRequested = false;
    _rescanTimer?.cancel();
    _periodicScan?.cancel();
    state = state.copyWith(isBusy: true, clearError: true);
    try {
      await _watchSubscription?.cancel();
      _watchSubscription = null;
      await _refreshing;
      await gateway.disconnect(binding);
      if (!_ownsBinding(binding)) return;
      state = const FolderSourceState();
    } on FolderAccessException catch (error) {
      if (!_ownsBinding(binding)) return;
      state = state.copyWith(isBusy: false, error: _message(error.failure));
    } catch (_) {
      if (!_ownsBinding(binding)) return;
      state = state.copyWith(isBusy: false, error: '無法解除資料夾授權');
    } finally {
      _disconnecting = false;
    }
  }

  Future<void> _restore(String binding) async {
    try {
      final status = await _gateway.restoreGrant(binding);
      if (!_ownsBinding(binding)) return;
      final connected =
          status == GrantStatus.valid || status == GrantStatus.stale;
      state = state.copyWith(
        grantStatus: status,
        displayLabel: connected ? '已授權資料夾' : null,
        isBusy: connected,
      );
      if (connected) {
        await _startWatching(binding);
        if (_ownsBinding(binding)) await refresh();
      }
    } on FolderAccessException catch (error) {
      if (!_ownsBinding(binding)) return;
      final status = switch (error.failure) {
        FolderFailure.notFound => GrantStatus.missing,
        FolderFailure.permissionDenied => GrantStatus.denied,
        _ => state.grantStatus,
      };
      state = state.copyWith(
        grantStatus: status,
        isBusy: false,
        error: switch (error.failure) {
          FolderFailure.notFound => null,
          FolderFailure.permissionDenied => '資料夾授權已撤銷，請重新選取',
          FolderFailure.providerUnavailable => '此平台不支援 iCloud 資料夾授權',
          FolderFailure.fileNotDownloaded => '資料夾授權仍有效，但來源尚未完整下載',
          FolderFailure.transientIo => '資料夾授權暫時無法讀取，請稍後重試',
        },
        clearError: error.failure == FolderFailure.notFound,
      );
    } catch (_) {
      if (!_ownsBinding(binding)) return;
      state = state.copyWith(
        grantStatus: GrantStatus.denied,
        isBusy: false,
        error: '資料夾授權無法恢復，請重新選取',
      );
    }
  }

  Future<void> _refresh({required bool showProgress}) async {
    final binding = _bindingId;
    try {
      final gateway = _gateway;
      final snapshot = gateway is FolderSourceInventoryGateway
          ? await (gateway as FolderSourceInventoryGateway).scanSource(binding)
          : null;
      final entries = snapshot?.entries ?? await gateway.scan(binding);
      if (_disconnecting || !_ownsBinding(binding)) return;
      if (snapshot != null || state.importProgress.isNotEmpty) {
        state = state.copyWith(
          displayLabel: snapshot?.displayLabel,
          sourceIdentity: snapshot?.sourceIdentity,
          clearImportProgress: true,
        );
      }
      final result = await ref.read(reconcileFolderInventoryProvider)(
        binding,
        entries,
      );
      if (_disconnecting || !_ownsBinding(binding)) return;
      ref.invalidate(libraryViewModelProvider);
      ref.invalidate(libraryFoldersProvider);
      ref.invalidate(libraryAssignedMaterialsProvider);
      state = state.copyWith(
        grantStatus: GrantStatus.valid,
        entries: entries,
        conflicts: result.conflicts,
        reconciliationSummary:
            result.importedAudio +
                    result.updatedAudio +
                    result.importedSubtitles +
                    result.renamedAudio +
                    result.failures +
                    result.ambiguousSubtitles +
                    result.importedLearning +
                    result.unmatchedLearning +
                    result.learningFailures >
                0
            ? '新增媒體 ${result.importedAudio}、更新媒體 ${result.updatedAudio}、字幕 ${result.importedSubtitles}、'
                  '學習教材 ${result.importedLearning}、未配對 ${result.unmatchedLearning}、失敗 ${result.learningFailures}；'
                  '改名沿用 ${result.renamedAudio}、歧義 ${result.ambiguousSubtitles}、'
                  '失敗 ${result.failures}'
            : null,
        clearSummary: true,
        isBusy: showProgress ? false : state.isBusy,
        clearError: true,
        clearImportProgress: true,
      );
    } on FolderAccessException catch (error) {
      if (_disconnecting || !_ownsBinding(binding)) return;
      state = state.copyWith(
        grantStatus: error.failure == FolderFailure.permissionDenied
            ? GrantStatus.denied
            : state.grantStatus,
        isBusy: showProgress ? false : state.isBusy,
        error: _message(error.failure),
        clearImportProgress: true,
      );
    } catch (_) {
      if (!_disconnecting && _ownsBinding(binding)) {
        state = state.copyWith(
          isBusy: showProgress ? false : state.isBusy,
          error: '資料夾掃描或匯入失敗',
          clearImportProgress: true,
        );
      }
    }
  }

  Future<void> _startWatching(String binding) async {
    await _watchSubscription?.cancel();
    if (!_ownsBinding(binding)) return;
    _periodicScan?.cancel();
    _periodicScan = Timer.periodic(const Duration(minutes: 5), (_) {
      if (_ownsBinding(binding) && state.grantStatus == GrantStatus.valid) {
        unawaited(refresh(showProgress: false));
      }
    });
    _watchSubscription = _gateway
        .watch(binding)
        .listen(
          (_) {
            if (!_ownsBinding(binding)) return;
            _rescanTimer?.cancel();
            _rescanTimer = Timer(const Duration(milliseconds: 350), () {
              if (_ownsBinding(binding)) {
                unawaited(refresh(showProgress: false));
              }
            });
          },
          onError: (_) {
            if (!_ownsBinding(binding)) return;
            state = state.copyWith(error: '資料夾監看中斷，請重新整理');
          },
        );
  }

  bool _ownsBinding(String binding) =>
      ref.mounted &&
      binding == _bindingId &&
      binding == folderBindingForAccount(ref.read(accountScopeProvider));

  String _message(FolderFailure failure) => switch (failure) {
    FolderFailure.permissionDenied => '資料夾權限已撤銷，請重新選取',
    FolderFailure.providerUnavailable => '此平台不支援 iCloud 資料夾授權',
    FolderFailure.fileNotDownloaded => '檔案尚未從 iCloud 下載',
    FolderFailure.notFound => '資料夾或檔案不存在',
    FolderFailure.transientIo => '資料夾讀取失敗，請稍後重試',
  };
}
