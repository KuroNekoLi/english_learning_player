import '../../../core/sync/progress_sync_policy.dart';
import '../../../core/sync/sync_contracts.dart';
import '../../progress/services/progress_sync_coordinator.dart';
import '../data/firebase_library_sync.dart';
import '../data/firebase_material_transport.dart';
import '../data/sync_diagnostics.dart';
import 'cloud_sync_coordinator.dart';

/// Serializes outbound media, library, and progress outbox passes.
final class SyncPassOrchestrator {
  SyncPassOrchestrator({
    required this.uid,
    required this.isReadOnly,
    required this.hasDueMedia,
    required this.transport,
    required this.consent,
    required this.clock,
    this.library,
    this.coordinator,
    this.progressCoordinator,
  });

  final String uid;
  final bool isReadOnly;
  final Future<bool> Function(DateTime now) hasDueMedia;
  final FirebaseMaterialTransport transport;
  final SyncConsentProvider consent;
  final FirebaseLibrarySync? library;
  final CloudSyncCoordinator? coordinator;
  final ProgressSyncCoordinator? progressCoordinator;
  final DateTime Function() clock;

  Future<SyncRunResult>? _mediaPass;
  DateTime? _lastProgressRemoteSyncAt;
  Future<SyncRunResult>? _progressSyncPass;
  bool _forceProgressSyncQueued = false;

  SyncPhase mediaResultPhase = SyncPhase.media;
  String? mediaIssueCode;

  Future<SyncRunResult> sync({
    bool mediaOnly = false,
    bool retryPermissionDeniedStandaloneSubtitles = false,
    void Function(SyncPhase)? onPhase,
  }) async {
    if (isReadOnly) return SyncRunResult.idle;
    final status = await (_mediaPass ??= _runMediaPass(
      retryPermissionDeniedStandaloneSubtitles:
          retryPermissionDeniedStandaloneSubtitles,
      onPhase: onPhase,
    ));
    return !mediaOnly && status == SyncRunResult.idle
        ? syncProgress(force: true)
        : status;
  }

  Future<SyncRunResult> _runMediaPass({
    required bool retryPermissionDeniedStandaloneSubtitles,
    void Function(SyncPhase)? onPhase,
  }) async {
    try {
      return await _syncMedia(
        retryPermissionDeniedStandaloneSubtitles:
            retryPermissionDeniedStandaloneSubtitles,
        onPhase: onPhase,
      );
    } finally {
      _mediaPass = null;
    }
  }

  Future<SyncRunResult> _syncMedia({
    required bool retryPermissionDeniedStandaloneSubtitles,
    void Function(SyncPhase)? onPhase,
  }) async {
    mediaResultPhase = SyncPhase.media;
    mediaIssueCode = null;
    void observe(SyncPhase phase) {
      try {
        onPhase?.call(phase);
      } catch (_) {
        /* diagnostics only */
      }
    }

    final runner = coordinator;
    if (runner == null) return SyncRunResult.idle;
    if (!await consent.isCloudSyncEnabled(uid)) {
      return SyncRunResult.waitingForConsent;
    }
    if (retryPermissionDeniedStandaloneSubtitles) {
      await runner.retryPermissionDeniedStandaloneSubtitles();
    }
    if (!await hasDueMedia(clock())) return SyncRunResult.idle;
    await transport.documents.checkCollectionAccess(uid, [
      'users',
      uid,
      'materials',
    ]);
    var mediaResult = SyncRunResult.uploaded;
    for (var i = 0; i < 20; i++) {
      var claimedPhase = SyncPhase.media;
      final status = await runner.runOne(
        onClaim: (kind) {
          claimedPhase = switch (kind) {
            SyncOperationKind.material => SyncPhase.audio,
            SyncOperationKind.subtitle => SyncPhase.subtitles,
            SyncOperationKind.standaloneSubtitle =>
              SyncPhase.standaloneSubtitles,
            SyncOperationKind.learning => SyncPhase.learning,
          };
          observe(claimedPhase);
        },
      );
      if (status != SyncRunResult.uploaded) {
        mediaResultPhase = claimedPhase;
        mediaResult = status;
        break;
      }
    }
    if (mediaResult == SyncRunResult.waitingForAuthentication ||
        mediaResult == SyncRunResult.waitingForConsent) {
      return mediaResult;
    }
    try {
      observe(SyncPhase.library);
      final sent = await library?.push() ?? false;
      if (sent && mediaResult == SyncRunResult.idle) {
        mediaResultPhase = SyncPhase.library;
        return SyncRunResult.uploaded;
      }
    } on SyncFailure catch (error) {
      if (error.code == 'consent_required') {
        return SyncRunResult.waitingForConsent;
      }
      if (error.kind == SyncFailureKind.permissionDenied) {
        mediaIssueCode = safeSyncCode(error.code);
        mediaResultPhase = SyncPhase.library;
        return SyncRunResult.needsAttention;
      }
      rethrow;
    }
    return mediaResult;
  }

  Future<SyncRunResult> syncProgress({
    bool force = false,
    bool periodic = false,
  }) {
    if (isReadOnly) return Future.value(SyncRunResult.idle);
    final active = _progressSyncPass;
    if (active != null) {
      if (force) _forceProgressSyncQueued = true;
      return active;
    }
    final pass = _runProgressSyncSeries(force: force, periodic: periodic);
    _progressSyncPass = pass.whenComplete(() {
      _progressSyncPass = null;
    });
    return _progressSyncPass!;
  }

  Future<SyncRunResult> _runProgressSyncSeries({
    required bool force,
    required bool periodic,
  }) async {
    var result = await _runProgressSync(force: force, periodic: periodic);
    while (_forceProgressSyncQueued) {
      _forceProgressSyncQueued = false;
      result = await _runProgressSync(force: true, periodic: false);
    }
    return result;
  }

  Future<SyncRunResult> _runProgressSync({
    required bool force,
    required bool periodic,
  }) async {
    final runner = progressCoordinator;
    if (runner == null) return SyncRunResult.idle;
    final now = clock().toUtc();
    final last = _lastProgressRemoteSyncAt;
    if (periodic && last == null) {
      _lastProgressRemoteSyncAt = now;
      return SyncRunResult.idle;
    }
    if (!force && !ProgressSyncPolicy.cloudCheckpointDue(last, now)) {
      return SyncRunResult.idle;
    }
    var committed = false;
    for (var i = 0; i < 20; i++) {
      switch (await runner.runOne()) {
        case ProgressSyncRunResult.committed:
          committed = true;
          continue;
        case ProgressSyncRunResult.idle:
          if (committed) _lastProgressRemoteSyncAt = clock().toUtc();
          return committed ? SyncRunResult.uploaded : SyncRunResult.idle;
        case ProgressSyncRunResult.waitingForConsent:
          return SyncRunResult.waitingForConsent;
        case ProgressSyncRunResult.waitingForAuthentication:
          return SyncRunResult.waitingForAuthentication;
        case ProgressSyncRunResult.retryScheduled:
          _lastProgressRemoteSyncAt = clock().toUtc();
          return SyncRunResult.retryScheduled;
        case ProgressSyncRunResult.needsAttention:
          _lastProgressRemoteSyncAt = clock().toUtc();
          return SyncRunResult.needsAttention;
      }
    }
    if (committed) _lastProgressRemoteSyncAt = clock().toUtc();
    return SyncRunResult.uploaded;
  }
}
