# WP-33 Progress Handoff

目前在 `codex/wp-33-incremental-cloud-sync`。WP-33.0 已完成（保留明列的 Emulator scale/read billing、peak RSS、first playback 量測限制）；完成起始狀態檢查、612/5 全套 Flutter test、Rules/Functions Emulator suite、SQLite 與 Fake REST 全量目錄替換基準 harness。

## 已決策

- WP-33.1 已 ACCEPTED（限本機/Emulator）：Firestore document trigger journal + REST delta pull + 低頻 full reconciliation；拒絕全域 revision 與 Snapshot Listener。詳見 `ARCHITECTURE_DECISION.md`、ADR-039。
- 來源文件寫入與 journal append 不原子；依 at-least-once/亂序處理，事件以 CloudEvent ID 冪等建立。游標只有在事件套用與 SQLite 本機狀態同一 transaction 成功時才能前進。
- WP-33.2 已完成：LocalDatabase v26 新增 scoped delta cursor/inbox/state；event staging 可冪等重播，local apply、ack 及 cursor update 共用 transaction；8 個 Store/migration tests 通過，`flutter analyze --no-pub` 0 issues。
- WP-33.3 進行中：新增 CloudEvent-idempotent Firestore triggers、Owner/Reader read-only journal rule、REST `runQuery` transport、per-material SQLite delta apply，及預設關閉的 `ELP_SYNC_DELTA_ENABLED` flag。Functions Emulator 載入 8 trigger；Admin SDK direct-write 測試改用 Functions 套件的 Emulator Firestore client後通過 `npm run test:firebase`。Bootstrap 在 full pass 後以空 cursor 開始 journal replay，避免 timestamp tie/trigger delay 漏項。

## 下一步

1. WP-33.3：完成 runtime delta Emulator tests、scope read/write Rules 覆蓋及 tests/analyze；核實 100+ event pagination。
2. WP-33.4–33.8：補全 collection hydration、適應式排程、一致性、diagnostics 與 Fake/Emulator regression。
3. WP-33.9：完成 feature flag、fallback、retention、index/backfill/rollback 計畫；不部署或接觸正式資料。

## 未完成/阻礙

- CodePilot Gateway 可用但此 repository 未登錄；需環境管理者將 ELP 加入該 MCP 的核准 project registry，才能使用該工具驗本地圖/工作樹。此 repo 目前可用本機工具及 GitHub source。
- CodePilot container runner 不可用，因 Docker daemon 未啟動；本機 Flutter/Dart 測試可用。
- Fake REST 和 SQLite baseline 已完成；delta Emulator coverage 正在擴充，尚無 100–10k Emulator 讀寫基線或已驗證正式 billing 改善數據。
