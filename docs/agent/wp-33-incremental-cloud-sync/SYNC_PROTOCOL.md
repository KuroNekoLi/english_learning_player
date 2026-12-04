# WP-33 — Sync Protocol (草案)

狀態：待 WP-33.1 ADR 選定 protocol。以下是不可破壞的約束，不代表已採用 revision/journal schema。

## 身分與隔離

任何持久同步位置須以 Firebase project、登入/本機 account owner UID、Cloud Owner UID、entity/collection 類型及 protocol version 組合成不可混淆的 scope key。Reader profile 的本機資料仍隔離；cloudUid 只用於授權讀取路徑。

## 傳輸與套用約束

1. 初次或明確 recovery/reconciliation 可完整列舉並寫入本機。
2. Delta 必須包含所有被支援 entity 類型；material、Library Changes、subtitle manifest、mutable Learning current、standalone subtitle 及 progress 變更不可互相推定。
3. 分頁以穩定排序＋唯一 tie-breaker；每頁處理冪等。
4. 先把變更套用至 SQLite transaction，再以相同 scope 更新 cursor/checkpoint。崩潰重放可重複套用；cursor 不可先於資料。
5. 遠端刪除需要明確 tombstone/觀察狀態；保留本機進度、收藏及歷史，除非各自契約明確授權刪除。
6. Cursor 過期、格式升級或不連續時回到 scoped full reconciliation，不猜測跳過位置。
7. 同步/下載再次檢查身份與 consent；播放位置由本機 playback session 管理，遠端進度只產生 canonical/candidate，不即時 seek。

## Learning Content

保留 WP-32.3.1 的固定 Firestore `learningDocuments/current` 與 Storage `learning/{materialId}/current`。SHA-256 相同可命中本機 bytes，但仍驗證 manifest 和當前字幕 anchors。同步故障不得把未驗證內容設為 current。
# WP-33 Delta Protocol v1 — Local Persistence

WP-33.2 完成本機 scope、inbox 與 applied cursor 契約。WP-33.3 加入 Cloud Function trigger writer、REST feed reader 及 materials catalog delta；正式 Firestore Rules 與 8 個 journal Functions 已部署至 `english-learning-player-auth`。尚無 App 發布或正式 runtime 驗收。

## Scope

每個 checkpoint key 包含 Firebase `projectId`、本機 `localUid`、雲端讀取者實際 `cloudOwnerUid`、`entityScope`、`protocolVersion`。因此同一 Reader 登入和 Owner 登入、Firebase 專案切換、collection 或 protocol 升版都不會錯用游標。

## Inbox 與確認

`stageEvents` 以 scoped `eventId` 主鍵冪等落地整頁事件，不推進 applied cursor。`pendingEvents` 依 journal server timestamp 秒/奈秒及文件名稱排序。使用者資料網路 hydration 應先完成，再呼叫 `applyAndAdvance`；其 callback 僅可執行本機 writes。callback、inbox `queued→applied` 及 cursor upsert 在同一 Drift transaction 內。若 callback 或 SQLite write 失敗，交易回滾，事件可重播且 cursor 不變。

Firestore Timestamp 原始 RFC3339 字串保留供 REST `startAt` cursor 使用；SQL 另外保存秒和奈秒，避免 `DateTime` 微秒精度造成順序錯判。相同 timestamp 以完整 journal document name 作唯一 tie-breaker。舊事件不能把 cursor 往回移動。

## Schema

- LocalDatabase schema v26 新增 `sync_delta_cursor`、`sync_delta_inbox`、`sync_delta_state`。Inbox 作為 crash-safe fetched page cache；cursor 表示已成功套用的位置，不表示僅已下載的位置；state 可表達首次 full reconcile 已完成但 feed 尚無事件。
- v24→v26 不動既有使用者資料、outbox、教材或 Learning current；測試建立既有 queued outbox row、降至 v24、migration 後確認仍存在。
- 啟用 delta 的第一輪先完成既有全量目錄/hydration，成功後初始化 scopes 並保留空 cursor；下一輪從 journal 起點重放事件。這避免以不保證唯一的 server timestamp 建立 bootstrap 高水位而漏掉併發/延遲 trigger；已由 full reconcile 覆蓋的事件會冪等重放。若 Learning hydration 遇到暫時錯誤，不初始化游標，保留全量重試。
- Trigger event journal 分 entity scope 寫入 `/users/{uid}/syncChanges/{entityScope}/events/{sha256(sourcePath + CloudEventId)}`；payload 不複製資料內容。App 以 `createdAt ASC, __name__ ASC` 及 exclusive `startAt` cursor 用 Firestore REST `documents:runQuery` 續頁。
- 尚未定義 journal retention expiry policy；expiry detection/full reconciliation 留待 WP-33.5/33.9。
