# WP-33 Progress Handoff

目前在 `codex/wp-33-incremental-cloud-sync`。WP-33.0 已完成（保留明列的 Emulator scale/read billing、peak RSS、first playback 量測限制）；完成起始狀態檢查、612/5 全套 Flutter test、Rules/Functions Emulator suite、SQLite 與 Fake REST 全量目錄替換基準 harness。

## 已決策

- WP-33.1 已 ACCEPTED（限本機/Emulator）：Firestore document trigger journal + REST delta pull + 低頻 full reconciliation；拒絕全域 revision 與 Snapshot Listener。詳見 `ARCHITECTURE_DECISION.md`、ADR-039。
- 來源文件寫入與 journal append 不原子；依 at-least-once/亂序處理，事件以 CloudEvent ID 冪等建立。游標只有在事件套用與 SQLite 本機狀態同一 transaction 成功時才能前進。
- WP-33.2 已完成：LocalDatabase v25 新增 scoped delta cursor/inbox；event staging 可冪等重播，local apply、ack 及 cursor update 共用 transaction；6 個 Store/migration tests 通過，`flutter analyze --no-pub` 0 issues。

## 下一步

1. WP-33.3：Functions journal writer 和 REST client pull；Emulator 驗證 CodePilot 等價直接 Firestore writes、刪除與 Reader scope。
3. WP-33.4–33.8：目錄 delta、hydration、排程、一致性、diagnostics 與 Fake/Emulator regression。
4. WP-33.9：完成 feature flag、fallback、retention、index/backfill/rollback 計畫；不部署或接觸正式資料。

## 未完成/阻礙

- CodePilot Gateway 可用但此 repository 未登錄；需環境管理者將 ELP 加入該 MCP 的核准 project registry，才能使用該工具驗本地圖/工作樹。此 repo 目前可用本機工具及 GitHub source。
- CodePilot container runner 不可用，因 Docker daemon 未啟動；本機 Flutter/Dart 測試可用。
- Fake REST 和 SQLite 基線已完成，但沒有 WP-33 Emulator 基線或產品 code changes；因此不能宣稱增量同步已完成或讀取降低達標。
