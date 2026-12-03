# WP-33 Progress Handoff

目前在 `codex/wp-33-incremental-cloud-sync`。WP-33.0 已完成（保留明列的 Emulator scale/read billing、peak RSS、first playback 量測限制）；完成起始狀態檢查、612/5 全套 Flutter test、Rules/Functions Emulator suite、SQLite 與 Fake REST 全量目錄替換基準 harness。

## 下一步

1. WP-33.1：完成 A–F 技術選項研究與 ADR；特別處理 CodePilot 外部寫者（Firebase Admin SDK）無法經 App Outbox 的情況。
2. WP-33.2：設計 scoped durable cursor/inbox，驗證 SQLite cursor commit 與 replay。
3. 後續逐步實作目錄 delta、hydration、排程與診斷，對未量測的 Emulator/播放指標補測。
4. 依決策逐個 WP 實作，先協定、cursor transaction/migration，再 catalog delta、hydration、排程、diagnostics。

## 未完成/阻礙

- CodePilot Gateway 可用但此 repository 未登錄；需環境管理者將 ELP 加入該 MCP 的核准 project registry，才能使用該工具驗本地圖/工作樹。此 repo 目前可用本機工具及 GitHub source。
- CodePilot container runner 不可用，因 Docker daemon 未啟動；本機 Flutter/Dart 測試可用。
- Fake REST 和 SQLite 基線已完成，但沒有 WP-33 Emulator 基線或產品 code changes；因此不能宣稱增量同步已完成或讀取降低達標。
