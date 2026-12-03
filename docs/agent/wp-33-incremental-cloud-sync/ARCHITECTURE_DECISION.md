# WP-33.1 — Architecture Decision

狀態：**ACCEPTED，限本機實作及 Emulator 驗證**。尚未部署 Functions/Rules，未修改正式 Firebase。正式啟用須等 WP-33.8 Emulator 驗收及 WP-33.9 rollout gate。

## 證據與選擇

WP-33.0 Fake REST 基線的完整 `refresh()` 在 N 份教材時發出 `3N + ceil(N/100) + 2` 個 HTTP requests、讀回 N 個教材文件、執行 2N 個不存在的逐份文件 GET，另有 N 次字幕子集合空查詢。10,000 份合成教材耗時 11.12 秒、傳輸 8.23 MB（不含 HTTP/TLS framing）；SQLite 全量目錄替換執行 40,002 個可見 SQL 寫入語句及 10,000 次 asset lookup。這些是 Fake/SQLite 本機數據，不是正式 Firestore 計費數或裝置 SLA。

採用 **F：Firestore 變更通知日誌 + REST 增量拉取 + 低頻全量 reconciliation**。通知日誌由 Firestore 觸發器在源文件寫入後異步 append；client 不使用 Snapshot Listener，收到事件後重新讀取權威文件或刪除狀態。每個源文件的 create/update/delete 都形成冪等事件；按日誌時間與文件名排序，游標在本機變更及事件消費成功的同一 SQLite transaction 內提交。這保留現有跨平台 REST transport、離線本機資料及 Owner/Reader 權限模型，並涵蓋 CodePilot 直接寫 Firestore 的發布路徑。

觸發器採 at-least-once、可能亂序的假設；事件 ID 以 CloudEvent ID 導出，Admin transaction create-only 去重。日誌不保存教材內容、字幕、Token 或 Storage URL，只記 owner scope、源 collection/entity key、父教材 key、operation、source updateTime、schema/protocol version 與 journal server timestamp。事件處理依實體 key 冪等；重複事件只會重新讀目前權威狀態。Firestore source write 與觸發器 journal write **不原子**，故需要可重試觸發器、事件 retention 保護、游標過期偵測及全量 reconciliation；不可宣稱 exactly-once。

## 選項比較

| 方案 | 一致性、刪除、離線與游標 | REST / CodePilot / 四平台 | 成本、遷移與維護 | 判斷 |
|---|---|---|---|---|
| A Full Catalog Polling | 缺席可推測刪除但不能辨別暫時讀取缺漏；重啟簡單。 | 現況相容所有平台及直接發布。 | 每輪 O(N)；已量得 request、bytes 和本機寫入隨 N 成長。 | 保留作 reconciliation/fallback。 |
| B `updatedAt` + cursor | server timestamp 可減少 clock skew，但更新欄位相同需唯一 tie-breaker；硬刪除仍需 tombstone；中斷可續游標。 | 所有 App、CodePilot、Cloud Function writer 及子集合 writer 都要遵守欄位契約。既有多種 writer 難以原子保證。 | 索引和 writer 遷移中等，漏改 writer 會靜默漏資料。 | 不單獨採用。 |
| C 全域 monotonic revision | 可表達刪除及全序；寫資料與 revision 必須同交易，否則會漏事件；離線待送。 | 每個 writer 都需使用同一分配器，CodePilot 也須改造；SDK/REST 均可讀。 | revision 文件是 contention/hotspot，跨 Storage/Firestore 無原子性。 | 拒絕全域 revision。 |
| D Change Journal / Feed | 可保留刪除事件並支援續游標；本機先套用再 ack；journal 過期需重建。 | REST 可分頁；publisher 不需自行改造時，新增 trigger 可觀察直接 Firestore write。四平台共用協定。 | 每次雲端 source write 增加一次 function invocation 及 journal write；實作、index、Rules、retention 複雜度高。 | 作為增量載體。 |
| E Snapshot Listener | 即時但離線與 reconnect 可能重讀；硬刪除可由 listener change，但本機 cursor/ack 不等同 durable checkpoint。 | 目前是 REST-only transport，需四平台 SDK/lifecycle adapter；CodePilot 不受 listener 約束。 | 長連線、重連、reads/battery 增加，架構更廣。 | 不採主路徑。 |
| F Notification + incremental pull | journal 表示失效而非內容；client pull 權威狀態，刪除由事件表示；離線後按 durable cursor 補拉。延遲/失敗由 trigger retry 和低頻 reconcile 修復。 | REST 可用；Firestore trigger 觀察 App、CodePilot 及其他直接寫入者；Android/iOS/macOS/Web 共用。 | 一次額外 journal write/change，加 trigger、query/index、retention 和 rollout 成本。 | **採用**。 |

## 實作邊界及風險

- 只追蹤雲端同步契約中的資料路徑：`materials`、`subtitleTracks`、`learningDocuments`（保留 WP-32.3.1 `current`）、`standaloneSubtitleFiles`、`libraryChanges`、`progress`、`wordBank`、`wordContexts`。不追蹤日誌本身，不新增個人學習狀態同步。
- Storage bytes 經現有 manifest/hash 版本辨識；Storage 成功但 Firestore manifest 失敗不會產生增量事件，待 manifest 重試後觸發，另由 reconciliation 補漏。
- journal 查詢使用 `createdAt` + `__name__` 唯一排序鍵；cursor 帶 Firebase project、本機 UID、cloud owner UID、collection scope 及 protocol version。Reader 使用 cloud owner scope 讀取，但本機 UID 不共用 cursor。
- 事件處理不可只標記 cursor 而不套用本機資料；SQLite transaction 失敗時 cursor 保持不變。若遠端狀態在事件後再次改變，可套用更新狀態；新事件會再觸發重讀，操作具冪等性。
- 不使用全域序號、不改進度衝突政策、不修改 current learning contract、不做即時 listener、不觸發媒體下載；保留既有 on-demand/離線下載與字幕/Learning hydration 驗證。
- 日誌保留/過期門檻、Functions retry 監控與正式索引狀態須在部署前確定；目前沒有正式環境證據證明通知延遲上限或 Firestore read 計費下降幅度。

## rollout gate

先以 Emulator 驗證重送、亂序、刪除、UID 隔離、Reader read-only、CodePilot 等價直接文件寫入及中斷重啟；用 Fake 比較相同無變更/少量變更 request 數。初次部署採 feature flag 關閉、只新增 Functions/Rules 讀取權限和日誌，不移除舊欄位、不 backfill 正式資料。啟用後維持低頻全量 reconciliation；若增量失敗則保留游標並執行可觀察的 full fallback。正式部署、backfill、資料清除及發布仍需另行授權。

## 官方依據

- Firestore cursor 可配合排序欄位與唯一文件名續頁；REST StructuredQuery 含 `orderBy`、`startAt`、`limit`：<https://firebase.google.com/docs/firestore/query-data/query-cursors>、<https://firebase.google.com/docs/firestore/reference/rest/v1/StructuredQuery>。
- Firestore triggers 為 at-least-once 且不保證順序，handler 必須冪等：<https://firebase.google.com/docs/functions/firestore-events>。
- listener reads、斷線重連和空查詢成本按官方計價規則處理；不可將 Emulator/Fake 數據當正式計費：<https://firebase.google.com/docs/firestore/pricing>。
- 聚合文件指出單文件高頻更新會 contention；支持不使用全域計數器：<https://firebase.google.com/docs/firestore/solutions/aggregation>。
