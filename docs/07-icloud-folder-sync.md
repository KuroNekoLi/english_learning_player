# iCloud Drive 資料夾授權與同步（Apple 原生整合）

## 1. 架構定位
iCloud Drive 是**來源檔案系統**，不是跨 Android/iPhone/Mac 的資料同步後端。Mac 授權某資料夾 → 檢測變動 → 匯入本地 → Firebase 發佈；iPhone/Android 只需同 App 帳號即可取得雲端教材。

## 2. macOS 來源資料夾流程
```text
User selects folder via NSOpenPanel
 → Security-scoped bookmark saved locally
 → on launch resolve bookmark, renew stale bookmark
 → startAccessingSecurityScopedResource / NSFileCoordinator
 → initial full scan; observe FS events to schedule debounced rescans
 → enumerate M4A/MP3/WebM + SRT; check completeness and iCloud availability
 → ImportReconciler (hash, filename, existing mapping)
 → Local Repository + SyncOutbox
 → stopAccessing... when finished; dispose watcher at teardown
```
- 不硬寫 `~/Library/Mobile Documents/com~apple~CloudDocs`；用系統授權的 URL。
- `FolderBinding` 顯示名稱、playlistId 可雲端同步；security bookmark 值只存在該 Mac。
- 授權被撤銷、檔案在雲端但未下載、資料夾移動、Case/Unicode 差異、命名碰撞都要可修復提示。
- FSEvents / `DispatchSource` 的事件只表示「需要再掃描」，並非可直接信任的完整異動日誌；啟動時完整 reconcile，長期執行亦定期 reconcile。
- 只允許**來源讀取**，不得反向刪除或改寫 iCloud 原始檔案。

## 3. iOS 限制與實作順序
MVP iOS 只同步 Firebase 教材，不要求 iPhone 自己監控 iCloud 資料夾。日後可用 `UIDocumentPickerViewController`、Security-Scoped URL 做使用者選取資料夾與前景掃描；iOS 系統不保證 App 被終止/長時間背景時仍能監控任意資料夾。這不是 Firebase 的 bug。

## 4. Flutter ↔ Swift 契約
以 [FolderAccessGateway](../lib/core/platform/folder_access_gateway.dart) 隔離原生授權及來源讀取。

- `pickFolder(bindingId): Future<FolderHandle?>` 接受新綁定 ID，使用者取消回傳 null。
- `restoreGrant(bindingId): Future<GrantStatus>` 回傳 valid、stale、denied 或 missing。
- `scan(bindingId): Future<List<FolderEntry>>` 取得完整 inventory 或失敗。pendingDownload 仍代表檔案存在。
- `watch(bindingId): Stream<void>` 通知應重新掃描，取消訂閱時停止觀察。
- `stageFile(bindingId, relativePath): Future<Uri>` 由原生協調讀取並複製到 app staging，以 app 所有的檔案 URI 交接。
- `disconnect(bindingId)` 停止 watcher 並釋放綁定的本機 grant。原始資料夾為唯讀。

Channel 錯誤需區分 permissionDenied、providerUnavailable、fileNotDownloaded、notFound、transientIo。授權細節見 [ADR-007／008](12-decisions-and-risks.md)。

WP-11 實作由 `MethodChannelFolderAccessGateway` 對應 Swift `FolderAccessPlugin`。原生只將 bookmark data 存在 App container 的 UserDefaults，不回傳或記錄絕對來源路徑；每次掃描/複製以 start/stop 成對管理 security scope。掃描只回傳相對路徑、檔案大小、修改時間與 available/pendingDownload，不表示教材已匯入。只有 `notDownloaded` 算待下載；`downloaded` 表示本機有較舊副本，仍可唯讀取用。FSEvents 事件僅作 inventory invalidation，Flutter 以 350ms 合併事件後重做完整掃描與本機匯入。已授權期間啟動、手動重掃與每五分鐘補掃亦走同一路徑。檔案複製時驗證相對路徑、拒絕路徑穿越與任一路徑元件 symlink，使用 NSFileCoordinator 讀取並複製到 app-owned staging。

## 5. 掃描與去重政策
- 先依檔案名稱、大小、修改日期判別候選，穩定後讀取 hash；未完整下載不視為刪除。
- 音檔先到、字幕後到：建立 provisional material，後補雙語 subtitle tracks。
- rename 不應無故生成重複教材；優先以綁定來源 ID + 內容 hash + 上次記錄判定。
- 清單 sourceMissing 是非破壞性狀態。只有明確「從 App 雲端移除」才提交刪除操作。
- 大量檔案分批，提供掃描進度，尊重 Mac 電量、網路及儲存空間限制。

WP-12 本機 reconciliation：完整 inventory 成功返回後才將舊來源目錄標為缺席；available M4A/MP3/WebM 複製到帳號私有媒體並經 WP-02 importer 建立 material/outbox；本機 playlist entry 與來源目錄在 account DB 保存。WebM 可匯入、同步及下載；目前 just_audio 播放器不提供影片畫面播放。`匯入資料夾` 同時將所選資料夾建立為教材庫分類資料夾，並依來源相對路徑建立子資料夾、把教材放入對應分類。分類 ID 由帳號資料夾 binding 與相對目錄穩定計算，重掃會重用既有分類；根資料夾標題沿用選取資料夾名稱。新增媒體複製時沿用單檔匯入的進度卡，掃描/匯入完成後清除暫存進度。空資料夾不會出現在 inventory，因此不建立空的巢狀分類。pendingDownload 視為仍存在，不推導刪除。rename 只在同 binding 下找到唯一「本次未見的舊來源 + 相同 SHA-256」時沿用 material；多個候選保留為獨立教材，避免違反 ADR-020。**同一路徑的音訊 SHA-256 改變時，以唯讀 iCloud 來源為準，在本機以已驗證新 bytes 原地替換同一 material 的音訊引用，並排入更新後的 material outbox；教材 ID、資料夾、進度、收藏及學習記錄保留。**字幕候選由 WP-03 matcher 精確 stem 比對；含語言標記者按標記配對，單一同 stem 未標記 SRT 由內容自動偵測單語/雙語，歧義不自動選；手動選取優先，字幕晚到的下一次 reconcile 會匯入，重複 bytes 不重複建立 track。除此之外，每份可讀 SRT 都以獨立來源檔保存原始 bytes 與完整相對路徑，即使沒有同名影音、格式異常或無法辨識語言也不丟棄；接收端透過獨立 manifest 下載至目前帳號的本機資料庫。**相同 binding + 相對路徑的 SRT 以本機來源版本為準；若雲端 revision 較高，來源端提升 revision 後重送，接收端不會覆蓋本機來源副本。**來源 SRT 2 MiB 以下可同步；較大的 SRT 不會自動上傳並顯示同步錯誤。來源缺席只標記 source catalog，不刪教材、playlist entry、bookmark、progress 或雲端 SRT。雲端獨有項目保留，不因本機目錄沒有該路徑而刪除。

雲端資產目前統一限制為 200 MiB，接受 `audio/mp4`、`audio/mpeg`、`video/webm`。瀏覽器 multipart 路徑會在記憶體組合最多一個 200 MiB 資產；大檔上傳的記憶體與網路中斷風險仍需納入後續效能驗收。

來源匯入會逐層比對同一父分類下的名稱，沿用唯一符合的既有分類。對應分類內原始檔名與 SHA-256 一致的教材沿用原 ID，可以補字幕並保留播放進度、收藏和手動指定的字幕。多個資料夾候選、同名異內容或多份相同教材需在「設定與來源管理」處理。資料夾選擇保存在本機帳號資料庫，媒體處理決定另綁定目前檔案的 SHA-256。重新掃描或重開後會沿用。來源切換各自保存對應，書籤只提供原生唯讀授權。

字幕軌沿用既有教材 subtitle manifest；所有來源 SRT 另外寫入 `users/{uid}/standaloneSubtitleFiles/{fileId}`，原始 bytes 儲存在 `users/{uid}/subtitles/standalone-{fileId}/{sha256}`。Firestore 和 Storage Rules 只允許同一 UID 存取，拒絕唯讀 reader 寫入，且不允許刪除獨立來源 SRT。完整決策與版本衝突裁決見 [ADR-042](12-decisions-and-risks.md)。

使用者也可在任一教材分類（包含巢狀子資料夾）直接執行「匯入媒體至此資料夾」；選取後匯入的音訊會加入目前分類，並沿用單檔匯入進度及結果提示。這是手動選檔匯入，不會建立或更改 iCloud 來源授權。教材庫頂端的「匯入資料夾」只在 macOS 啟用；每次成功授權/掃描後都顯示來源名稱與 inventory 數量，拒權或掃描失敗時顯示可辨識錯誤。Android、iOS、Web 明確標示此功能僅 macOS，點擊會說明平台限制與「匯入媒體」替代方式；Web 仍使用手動多檔選取。

遠端清單與分類欄位經 `libraryChanges` 同步，包括 folder name、parent、material-folder assignment 與刪除標記；使用者明確選取的來源 binding、security-scoped bookmark 及來源相對路徑仍只保存在該 Mac。每次同步最多送出一批 20 筆 library changes，若尚有待送資料須再執行/等待下一輪同步。跨裝置實際顯示仍須確認正式 Rules 已部署且目標裝置更新到支援版本。

### 帳號目錄快照更新

Mac iCloud 來源掃描／上傳與 App 拉取是兩個獨立步驟：來源鏡像可直接把新增或變更的音訊/SRT 與分類 metadata 寫入同一 Firebase 契約，不需要 App 執行；App 再從 Firebase 讀取帳號快照及教材。教材、字幕 manifest、獨立 SRT 或 `libraryChanges` 寫入 Firebase 後，帳號目錄快照由 `projectCatalog*` Cloud Functions 交易更新，並同步推進 `syncV2/state` 與 journal；客戶端不直接寫快照。Functions 會在投影交易重新讀取當前來源文件，讓重試／延遲事件投影最新資料。**2026-12-06 已在 `english-learning-player-auth` 部署五個 Catalog Projector Functions，均為 ACTIVE，`ELP_ACCOUNT_SNAPSHOT_ENABLED=true`；實際 Mac 來源鏡像與快照 read-back 證據見 [WP-33.13](agent/wp-33-incremental-cloud-sync/WP-33.13.md)。**

## 6. macOS 常駐 Agent
可獨立規劃 `SMAppService` Login Item/Background Agent，但不納入最先端到端驗收。沒有 Login Item 時只有 App 程序正在運作才可能持續監控。Mac 必須開機、有網路、授權仍有效，才可能同步新檔。

## 7. Platform tests
- App restart bookmark 可恢復；搬移來源/撤銷授權後正確提示。
- 新增、變更、rename、部分寫入、SRT 晚到、空資料夾、icloud placeholder、重複檔案。
- FSEvents 漏失時全量掃描可補回。
- App 強制結束後不宣稱即時同步；重開後完成補掃。
- 使用 sandboxed macOS 實際簽章包測，而非只測 debug 模式。

WP-11 測試 ID T-FOLDER-01..10 覆蓋授權取消、grant 狀態與失敗映射、部分下載保留、watch invalidation/rescan、初次空狀態、解除授權及 Mac panel 顯示。macOS Release app 已建置並檢查到 app-sandbox + user-selected.read-only entitlement；實際 folder 授權、重啟恢復、撤銷以及 iCloud placeholder hydration 尚未在實際選取的測試資料夾中執行，不能以 fake 或 build 代替。
