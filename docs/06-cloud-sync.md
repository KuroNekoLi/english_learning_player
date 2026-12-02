# Firebase 跨裝置同步規格

## 1. 責任與順序
本機 Repository 更新 → transaction 寫 SQLite + SyncOutbox → SyncCoordinator 消費佇列 → Firebase Auth 身分檢核 → Storage 媒體傳輸 → Firestore metadata 交易/寫入 → 其他裝置前景重新整理或下載 → 本機 Repository merge → UI。

音檔與字幕二進位放 Cloud Storage，metadata/進度/收藏放 Firestore；不得將大型 base64 直接塞 Firestore。

內嵌雙語 SRT 的兩個語言軌可以共用原始檔案內容。字幕 manifest 的選用欄位 `cueProjection` 記錄 `bilingual`（下載後以本機相同規則取出對應語言）或 `original`（使用解析後的原字幕）。舊 manifest 未記錄此欄位時，英中軌的 SHA-256 相同才嘗試拆軌。發布會寫入此欄位的客戶端前，需先部署支援此欄位的 Firestore Rules。

字幕儲存時在同一筆 SQLite 交易中排入 `publishSubtitles`。新增或修改選中的字幕會更新該教材的待送工作。工作領取後讀取當下選中的字幕軌，並在同帳號的 `uploadMaterial` 完成後發布。下載到本機的教材和字幕仍只寫入快取。本機資料庫 v6 → v7 會為既有本機來源教材的已選字幕補排。暫時失敗使用既有 lease 與重試間隔。撤回同意時交還工作，待同意後再次同步。

iCloud 來源中的每個 `.srt` 另以 `standaloneSubtitleFiles` 保存原始 bytes、來源 binding、完整相對路徑、SHA-256 和版本，不要求它能解析或配對到教材。其 outbox 與 Storage/Firestore manifest 獨立於 subtitle track；字幕工作優先於大型媒體工作。接收端重新整理目錄時拉取所有 SRT manifest，先驗證 UID、路徑、大小及 SHA-256，再寫入當前本機帳號的 Drift scope。修改同路徑檔案依 `revision`、`updatedAtMs`，最後以 SHA-256 字典序作穩定平手裁決；採較新版本，遠端副本不排回傳工作。來源 SRT 單檔上限 2 MiB，雲端不提供刪除；iCloud 源檔移除不會刪除已同步的 SRT。

AI 學習教材依 WP-32.3.1 採固定 current Storage JSON 與 Firestore manifest，Owner 允許覆寫及刪除，Reader 唯讀；與音訊及字幕 hash-addressed objects 不同。字幕驗證後再啟用教材，hash 相同免重傳、未送本機選取受保護。SQLite v24 保留歷史與雲端觀察值；跨服務競爭與半完成寫入不啟用失配內容，依既有 outbox 重試。見 [交棒](agent/wp-32.3.1-mutable-learning-sync-handoff.md)。

## 2. 可靠性契約

- 接收端比較教材 ID 與已快取的 SHA-256，已下載的教材收到同 ID 的新版媒體時會排入下載。新檔通過雜湊、大小、媒體類型及遠端當前版本檢查後，更新原教材的音訊引用。教材 ID、分類、續播與收藏沿用。待上傳的本機媒體受保護。
- 雲端播放字幕依教材及語言取代先前下載的快取版本。下載時先核對內容及當前 manifest，再原子更新字幕軌和 cue。獨立手動匯入的字幕仍可選擇，手動選取同一雲端字幕時選取狀態會隨新版更新。原始獨立 SRT 沿用來源路徑的既有紀錄。
- 每項 outbox 有 `opId`（冪等）、`entityId`、`revision`、`attempts`、`nextRetryAt`、`lastError`。
- 連線錯誤採 exponential backoff + jitter，認證錯誤暫停待登入；對明確不可重試的權限錯誤展示原因。
- 媒體先上傳校驗 SHA-256、內容型態與大小，再發佈 `cloudReady` metadata；不可先寫可下載但缺檔案的資料。
- 手機預設「按需下載」；顯示 cloud-only/downloading/local-ready/error 狀態；本機快取容量上限可設定。
- 雲端資料與本地資料分層；FireStore 的離線快取不能取代檔案快取和 outbox 冪等操作。
- 來源檔案被移除：標記 sourceMissing；除非使用者明確執行刪除，不刪雲端資產或收藏。
- Firebase Storage 物件只允許 UID 擁有者讀取、上傳與刪除。因音訊及字幕物件路徑含 SHA-256，更新只允許 bytes 的 MD5/CRC32C 保持一致且保留 owner/hash 身分欄位；不同 bytes 必須以新雜湊建立新物件。App 刪除採教材刪除標記，媒體 GC 仍未提供。直接刪除 Storage 物件可能留下失效教材參照。

重試分類、jitter、持久化 lease 與重送規則見 [ADR-009](12-decisions-and-risks.md)。

## 3. 播放進度合併（ADR-012）
| 情境 | 規則 |
|---|---|
| Mac 暫停、iPhone 尚未播 | iPhone 開啟時讀取已確認的 Mac 進度 |
| Mac 與 iPhone 同時播放 | 正在播放的一方不被遠端更新強制 Seek |
| 同一 session 連續更新 | sequence 遞增，過期 sequence 不覆蓋較新值 |
| 離線 A 停在 5m，線上 B 停在 12m | A 恢復上線時保留候選衝突，不能無條件覆蓋 B |
| 兩候選無法排序 | 顯示選擇上次播放位置，選擇後才寫 canonical 版本 |
| 裝置時間不準 | 不以 client clock 作唯一依據 |

每筆 checkpoint 保存上次確認的 canonical revision。提交交易先查 opId receipt、再檢查該 session 的 sequence 及 baseRevision，版本不同時保留候選。純 Dart 規則已有測試，交易、Rules 與兩裝置整合由 WP-08／09／13 驗證。見 [ADR-012](12-decisions-and-risks.md)。

WP-09 的本機實作以 `ProgressRepository` 原子保存 checkpoint 與 `sync_outbox`。上層透過 `ProgressSyncTransport` 將穩定 opId/hash、checkpoint 和可選的 candidate resolution 送入伺服器交易；只有交易回覆後才更新本機 canonical 或標記候選已解決。PlayerViewModel 在正常教材開啟時讀取已確認 canonical；播放器執行中只合併資料，不將遠端 snapshot 回送為 seek 命令。正式 Firestore adapter/Rules 尚未接線，fake transaction 僅驗證契約。

預設每 15 秒寫本地 checkpoint 並排隊；暫停、seek 完成、切教材與生命周期退出寫 checkpoint。是否每 15 秒上傳遠端取決於前景/電量/成本；應合併 outbox 同實體連續進度。不要無限制每幀寫 Firestore。

首頁續播依 [ADR-036](12-decisions-and-risks.md)：每個帳號在本機保存最近播放教材與位置，首頁迷你播放器顯示名稱、時間、可用時的進度線，以及播放/暫停入口。離線可直接使用本機位置；已啟用同步的登入帳號，前景同步循環也會派送只有播放進度、沒有媒體工作的 outbox。遠端 canonical 僅更新持久化進度資料，不會在播放器播放中執行 seek。已同步版本以伺服器 revision 為序；基於舊 revision 的離線或競爭更新保留為衝突候選，交由使用者選擇。

## 4. 使用者與資料安全
- Firebase Auth UID 是每個路徑授權核心；Auth providers（Apple/Google/Email）由 ADR 決定。不同 Apple/Google 帳號要有安全明確的 Link Account 流程。
- Firestore/Storage Security Rules 拒絕讀寫其他 UID，限制文件允許欄位與可變更欄位；拒絕未登入用戶訪問私有教材。
- 使用 Firebase Emulator 寫正向、反向和隨機 UID 嘗試；不得只靠 Flutter UI 隱藏資料。
- Storage 不使用永久公開下載 URL；下載方式需驗證授權、Token 有效期限與快取安全。避免在 log 印出登入憑證與簽署 URL。
- 上傳大小限制與 Blaze 支出風險必須在上線前確認；使用者必須知道匯入教材會上傳至所選雲端帳號。

## 5. 觀察與重試
每一教材展示最後同步時間、cloud ready 或 error、失敗原因、手動重試；App 網路恢復觸發 outbox 重送，重啟後不遺失。匿名 telemetry 需另行同意；不得記錄字幕全文。

## 6. 最小整合測試
- A 裝置上傳同一內容兩次 → 僅一份對應資產。
- 模擬上傳成功但 Firestore 寫入失敗 → 重試成功，不會產生重複教材。
- 使用者 A 無法讀取 B 的 Storage/Firestore。
- 手機斷線收藏 2 句 → 復線後保留且不重覆。
- 登出 A 登入 B → 不能看到 A 私人教材或傳輸隊列。
- A/B 交錯播放進度測試，不發生意外 Seek。

## 7. WP-17 同帳號自動同步

Web 與原生版共用教材佇列、Firestore 資料格式、Storage 路徑和 SHA-256 驗證。登入有同步設定的環境後，在帳號頁選擇「開啟同步」或「稍後」。SQLite v8 在此裝置以 Firebase 專案與 UID 保存選擇。尚未選擇、讀取失敗、登出與同步關閉都不派送雲端工作。離線帳號的匯入仍留在原本的教材庫。

啟用後，App 或網頁處於使用狀態時每五秒讀取本機待送佇列。有到期的音檔或字幕工作才進行上傳前的 Firestore 權限檢查和傳輸。App 重開或回到前景後會重查，傳輸重試以持久化佇列為準。系統暫停程式後，由下次啟動或回到前景接續。「立即同步」仍可手動觸發，與自動上傳共用傳輸工作。

接收裝置開啟同步後，每次刷新會先保存雲端教材名稱、版本與資料夾階層，並以既有教材 ID 顯示在首頁與資料夾中。接著取得教材配對的 SRT 原始內容、獨立 SRT 與已確認的續播進度。使用中每兩分鐘刷新；已下載過的教材也會取得新版字幕和進度。已開啟的播放工作保留目前播放位置。

教材從現有離線副本播放；缺少副本或發現有新版時，經授權從 Firebase Storage 串流。舊版離線副本可以在離線時使用，更新離線檔後會替換同一教材的離線版。只有從教材更多選單選擇「下載供離線播放」或「更新離線檔」時，才請求並驗證完整的媒體檔。圓形進度與重試入口都在對應教材列。

Android 與 iOS 原生工作從前景接續時，只恢復這個本機帳號曾明確請求且 SHA-256 仍符合目錄的下載。正式串流發布及 IAM 前置條件見 [WP-30 交棒](agent/wp-30-on-demand-media-handoff.md)。

瀏覽器從 OPFS 或 IndexedDB 讀取媒體，逐段讀取後在送出前組合一個 multipart Blob，並取得目前 UID 的 Firebase ID token。上傳單檔限制為 200 MiB，Web 暫存 Blob 會使用相近的記憶體；目標瀏覽器仍需驗收峰值記憶體與大檔失敗復原。下載串流經原有校驗後寫入瀏覽器私有儲存。接受 `audio/mp4`、`audio/mpeg` 與 `video/webm`。

本機驗收以 demo Firebase Emulator 的合成音訊驗證。正式環境需要同一 Firebase 專案中的 Firestore `(default)` 資料庫、已部署的 `firestore.rules` 和既有 Storage bucket。正式專案的 Firestore 和 Storage 先前已就緒，Web 開發來源 `http://localhost:7357` 已設定 Storage CORS。進度同步使用已部署的 `syncProgress` Callable，區域預設為 `us-central1`，可用 `ELP_FIREBASE_PROGRESS_REGION` 覆寫。

### 手動同步離開頁面與 OS 背景傳輸

- 使用者在「帳號與同步」按「立即同步」後，可返回教材庫。返回只離開設定頁；本機 durable outbox 保留待辦，根層 `SyncLanding` 和同步 ViewModel 在 App 仍執行時繼續派送，不因 route dispose 而取消。
- 原生 Android/iOS 以 `background_downloader 9.6.6` 作為檔案傳輸 Adapter：Android 使用持久 WorkManager 工作，`TransferHint.largeFile` 啟用可暫停與工作時間限制後續接續；iOS 使用系統 background URLSession。這只承接已登入、已同意同步且已驗證的雲端音檔下載，不在原生 worker 內改寫 Drift 或教材狀態。
- 工作啟動前仍由 `CloudMaterialDownloadService` 驗證 UID、雲端 owner UID、裝置同意、Storage path、媒體類型、大小與 SHA-256 格式。原生下載只寫 App 私有 Application Support 暫存；App 恢復時再由既有 MediaStore 驗 SHA-256、大小、MIME 並原子發布。使用穩定的 UID/material/hash 任務 ID 避免重複排程；已完成但尚未匯入的工作在重新整理時重接並入庫。
- 同步同意撤回及登出會取消該雲端 UID 的原生下載工作。初始化只恢復原生追蹤，不在身分與同意確認前重排孤兒工作。登入 token 會隨系統請求保存在插件的 App 私有工作記錄中供下載重接；不保存 refresh token、不寫 log。這仍是受 OS 沙盒保護的短效 bearer token，需納入後續安全審查；重試會重新取得當前 ID token。
- 系統終止 App 時，iOS URLSession 與 Android WorkManager 可在平台條件允許時繼續或重試。iOS 使用者從多工畫面強制結束、Android 使用者強制停止、撤銷網路/背景限制、裝置重開或 OS 配額/資源限制時，不保證持續；下次開啟 App 會重查並恢復工作。Android 長任務受 WorkManager 執行時間限制而暫停後重跑；本版不使用需要通知權限的 UIDT/前景服務，因此不宣稱無限時立即傳輸。[Android WorkManager 長時間工作](https://developer.android.com/develop/background-work/background-tasks/persistent/how-to/long-running)、[Apple Background URLSession](https://developer.apple.com/documentation/foundation/urlsessionconfiguration/background%28withidentifier%3A%29)、[Apple 背景下載](https://developer.apple.com/documentation/foundation/downloading-files-in-the-background)
- 本機 fake 測試與平台 builds 不等於 OS 實機驗收。各平台實際暫停 App、系統終止、完成後重啟入庫、force-stop/force-quit 邊界仍要依 WP-29 的裝置步驟逐項記錄。

## 8. 教材分類、名稱與刪除同步

開啟自動同步的同一帳號，在支援此功能的裝置上共用 App 內的分類樹。雲端使用 `users/{uid}/libraryChanges/{field}_{entityId}`，記錄資料夾名稱、父資料夾、教材顯示名稱、教材分類歸屬及各自的刪除標記。分類使用穩定 ID，空資料夾和分組歸屬可先於音檔到達。SQLite v9 升級會補排此裝置既有的手動分類和成員。Mac 來源資料夾的存取權、書籤與路徑依裝置管理。

- 操作先寫本機並保留待送狀態，沿用前景自動同步與「立即同步」。每批最多 20 筆，暫時失敗排後續重試。同一欄位有新修改時，只確認已成功送出的操作 ID，保留尚未送出的版本。
- 名稱與位置分開合併。同欄位的離線衝突比較邏輯版本，再以操作 ID 排序。Firestore 寫入以讀取到的 `updateTime` 為前置條件，遇到競爭時重新讀取比較。多裝置同時移動導致循環時，循環內的資料夾顯示在首頁。[Firestore REST 寫入前置條件](https://firebase.google.com/docs/firestore/reference/rest/v1/Precondition)
- 資料夾刪除後，內容移至最近的上層可用資料夾或首頁。從資料夾內把教材移到另一資料夾會替換目前所在的分類，其他分類仍保留。移到首頁會移出所有分類。
- 教材刪除標記會持續生效，避免離線裝置重新顯示或下載已刪教材。收藏、學習紀錄和檔案內容保留，實體檔案回收仍由 ADR-019 追蹤。新版須先部署對應 Firestore Rules，且每台裝置都需更新 App。既有媒體文件格式不變。

## 9. `kuroneko_li` 獨立帳號唯讀讀取（ADR-035）

- `kuroneko_li` 是獨立 Firebase Auth 使用者，Firebase email 欄位使用固定 alias `kuroneko_li@english-learning-player-auth.firebaseapp.com`；UI 只讓使用者輸入 username。其 Firebase UID、本機資料庫和媒體副本都與 Google owner 分離。
- Google owner 需由 `provisionReadOnlyLogin` callable 建立 reader。Callable 只接受 Google provider，並檢查部署參數 `ELP_READONLY_OWNER_UID`；它以 Admin SDK 設定 reader 的 `elpReadOnlyOwnerUid` custom claim。客戶端不能自行授予此 claim。
- App 以登入 UID 作本機 `AccountScope`，以 `cloudUid`（server claim 指向的 Google UID）讀取雲端清單、教材、字幕與進度。讀取資料及進度只落在 reader 的本機 scope。Reader 不建立媒體上傳、library 變更及進度同步的 writer coordinator。
- Firestore／Storage Rules 只允許 reader 讀取 claim 所指 owner 路徑，所有寫入仍要求 `auth.uid == ownerUid` 且非 reader。`syncProgress` callable 也拒絕 reader。客戶端 UI 狀態不作為安全邊界。
- 使用者回報已在 Firebase Console 啟用 Email/Password；本機未連線驗證此 Console 狀態。Rules/Callable 未部署前不可宣稱正式唯讀已生效。部署前須取得 Google owner UID 設定 `ELP_READONLY_OWNER_UID`，先跑 Emulator，再部署 Rules 與 Functions 並實測 reader read/deny-write。

## 10. 單字庫多段原句（WP-24 / ADR-039）

- 舊收藏仍放在 `users/{uid}/wordBank/{word}`；每段原句另放 `users/{uid}/wordContexts/{contextId}`，context 文件 append-only。其 ID 是 `OriginalWordContext.dedupeKey` 的 SHA-256；REST create-only 重試需讀回並比對 owner、詞、ID 與 payload，不能覆寫衝突文件。
- context payload 只含原句快照、翻譯、教材引用和 offset 修正後的音訊毫秒區間；字幕原始 bytes/cue 仍遵守原教材同步規則，不新增遠端字幕文字索引。新資料以 owner UID 路徑保存。
- owner 拉取收藏後，以該 owner 本機字幕軌掃描已存詞，將其他命中句排入 contexts 待送表。字幕 track/cue 變更版本會在下次同步重新掃描，即使沒有 wordBank outbox；同一 cue 冪等去重。先有單字或先有字幕都可補配。
- 單字庫同步會對已有例句的教材核對遠端字幕。遠端字幕的語言、雜湊和版本確認後，以同一教材的最新例句取代顯示中的舊快照，包含只有中文翻譯更動，或新版已無該字的情況。帳號本機快取保存最近驗證結果，未下載音檔與唯讀帳號也能更新。既有 Firestore 例句是發現教材的相容來源。
- 有 `elpReadOnlyOwnerUid` claim 的 reader 使用 claim 指定的 owner 路徑讀取 context，但不發布其本機補配。Rules 必須先部署才可啟用新同步；未更新 Rules 的正式環境可能拒絕新增 context。生產資料回填僅能由已同意同步的可寫 owner 裝置執行，且需本機具備對應字幕軌。詳見 [WP-24](agent/wp-24-multi-context-handoff.md)。
