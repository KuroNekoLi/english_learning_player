# WP-33 — Data Consistency

狀態：WP-33 增量同步核心與 24 小時週期對帳已實作；正式 Firestore Rules 與 8 個 journal Functions 已部署。尚未回填或修改正式教材資料，App 發布與裝置端一致性驗收仍待完成。

| 情境 | 要求的安全行為 |
|---|---|
| Initial sync | scoped full catalog/child entity scan；資料落地後才記初始化 checkpoint。 |
| Incremental pages | 每頁可重放；頁面最後一筆 cursor 與寫入本機資料在同一 SQLite transaction。 |
| Interrupted page | 回復到上次已提交 cursor，重取未確認頁；冪等 upsert 防重複。 |
| Partial entity failure | 不推進涵蓋失敗 entity 的 checkpoint；可記 entity-specific retry，不能假裝全同步。 |
| Cursor lost/expired | 明確進行 reconciliation；本機 user data/歷史保留。 |
| Account switch | 在每次外部請求及本機 commit 前確認 project/UID/scope；拒絕舊 pass 寫新 scope。 |
| Delete | 消費 tombstone並保留歷史、進度、收藏；material visibility 和 payload retention 分開定義。 |
| Concurrent updates | 使用 server version/precondition 或既有 entity conflict rules；播放 progress 走 candidate resolution，不用 LWW。 |
| Storage/Firestore split | 先驗 bytes hash 和最新 manifest；不一致則不啟用、留待重試。 |

## Migration 必驗

現有本機 schema v24 是起始版本。Migration 必須測舊資料、不同 owner scope、`learning_cloud_current`、待送 Learning Outbox、字幕/媒體/進度/收藏，並執行 `PRAGMA foreign_key_check`。取消/崩潰注入需證明 cursor 和 entity transaction 不會分離。
# WP-33.2 consistency contract

- Scope key is `(project, local UID, cloud owner UID, entity type, protocol version)`; account switching and Owner/Reader usage cannot inherit another scope's cursor.
- A received page is staged in the local inbox before network pagination can be retried. `stageEvents` is idempotent on `eventId`.
- The applied cursor moves only in the same SQLite transaction as successful local entity writes and inbox acknowledgement.
- Failed local writes roll back the cursor and acknowledgement. The event remains pending and can be replayed.
- Events are replayed in timestamp nanoseconds plus document-name order; an older event cannot regress the cursor.
- Hydration/network work must complete before entering `applyAndAdvance`; do not keep a SQLite write transaction open over network I/O.
- LocalDatabase v24→v27 preserves existing outbox and user data; v26→v27 adds nullable `last_reconciled_at_ms` without resetting existing scope/cursor state. No remote schema migration/backfill was run.
- First delta enablement completes the existing full reconcile, then stores initialized scope state and its reconciliation time with an empty cursor; the next pass replays the journal from its beginning. This avoids assuming server timestamps are unique during concurrent/delayed trigger delivery. Already reconciled events are applied idempotently. Transient Learning hydration failure leaves scopes uninitialized so full reconciliation repeats.
- After initialization, a persistent 24-hour timer triggers a full reconciliation on the next catalog refresh. Successful completion updates every initialized scope's reconciliation time transactionally; failed/incomplete hydration does not mark it complete. Ordinary journal polling keeps the existing adaptive 2–15 minute catalog-refresh cadence. Device clock rollback delays (rather than accelerates) the next scheduled reconciliation.
- Runtime hydrates remote content first and only then atomically acknowledges inbox state and cursor. Hydration writes are individually transactional and replayable; a crash between hydration and cursor update repeats the same idempotent fetch. Pure local event applications can use `applyAndAdvance` to put domain writes and cursor in one transaction.

Remote eventual consistency, Functions trigger delivery latency, retention expiry and CodePilot write observation are not yet tested. See WP-33.3/33.8 gates.
