import '../../../core/sync/sync_contracts.dart' show SyncFailure, SyncFailureKind;
import '../data/sync_diagnostics.dart' show SyncPhase;
import 'cloud_sync_coordinator.dart' show SyncRunResult;

String formatSyncRunMessage(SyncRunResult result, SyncPhase phase) =>
    switch (result) {
      SyncRunResult.uploaded => '${phase.label}：已完成一批操作。',
      SyncRunResult.idle => '${phase.label}：本輪沒有可立即送出的操作。',
      SyncRunResult.retryScheduled => '${phase.label}暫時失敗，操作已留在佇列。',
      SyncRunResult.needsAttention => '${phase.label}有操作需要檢查。',
      SyncRunResult.waitingForAuthentication => '請重新登入以繼續同步。',
      SyncRunResult.waitingForConsent => '請先允許同步。',
    };

String formatSyncFailureMessage(SyncFailure error) => switch (error.code) {
  'sync_v3_sequence_gap' => '雲端同步版本落差或索引尚未就緒，請稍後重試。',
  'sync_v3_not_active' || 'sync_v3_domain_not_ready' => '雲端同步索引正在初始化中，請稍後再試。',
  'personal_sync_not_initialized' ||
  'personal_sync_bootstrap_failed' => '個人同步索引尚未建立完成，已先保留共用教材存取。',
  'platform_catalog_not_ready' => '平台共用教材索引暫時尚未就緒，請稍後重試。',
  'invalid_sync_v3_record' => '雲端同步索引格式驗證未通過，請確認應用程式已更新至最新版本。',
  _ => switch (error.kind) {
    SyncFailureKind.unauthenticated =>
      error.code == 'sign_in_account_link_required'
          ? '這個帳號已有其他登入方式，請使用原本的登入方式。'
          : '登入失敗或已過期，請重新登入。',
    SyncFailureKind.permissionDenied => '沒有這項同步權限。',
    SyncFailureKind.transient => 'Firebase 暫時無法連線，請稍後重試。',
    SyncFailureKind.invalidData => '同步資料未通過驗證。',
  },
};
