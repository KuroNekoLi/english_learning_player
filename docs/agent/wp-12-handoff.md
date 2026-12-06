# WP-12 交棒摘要：資料夾掃描重整

## 完成範圍

- 新增 `FolderImportReconciler`，透過 `FolderAccessGateway` 取得完整 inventory、交由 WP-02 `AudioImportService` 匯入 app-private media / material / material outbox，並呼叫 WP-03 `SubtitleFilenameMatcher`、`SubtitleImportService` 處理已到或晚到字幕。
- 新增 `FolderReconciliationRepository` 契約及 SQLite 實作。Drift schema v6 新增 `playlists`、`playlist_entries`、`folder_source_entries`；owner 複合鍵/外鍵限制每個 account namespace。v5→v6 migration 只新增表，不修改既有 material / bookmark / progress。
- Library 的 Mac folder panel 新增「匯入並更新清單」操作與結果摘要。
- 從 Library 使用「匯入資料夾」時，選取的來源資料夾會成為教材庫分類根資料夾，inventory 中的相對目錄會建立為巢狀分類，音訊教材加入對應分類。使用 binding + 相對目錄計算穩定分類 ID，重掃重用分類；單檔複製進度顯示在 Library 既有匯入卡片中。空的巢狀來源目錄不會建立，因原生 inventory 僅回傳檔案。
- 本機來源相對路徑留在 account DB，不進 material outbox 或 remote payload。來源唯讀；掃描缺席不刪 material、playlist entry、bookmark 或 progress。
- 同一路徑音訊的 SHA-256 改變時，現在沿用原 material ID 原地替換已驗證的本機 asset，保留標題、資料夾、播放進度、收藏與學習記錄；transaction 更新音訊引用並排入最新版 material outbox。來源缺席但雲端仍有的教材不做刪除。
- 所有可讀來源 SRT 均依 binding + 相對路徑增量更新。SQLite 記錄 `is_source`；雲端 pull 不覆蓋來源檔。若遠端 revision 較高，來源端以 `remote revision + 1` 排新版送出；非來源裝置仍下載遠端版本。
- 2026-12-06 驗證新增：同路徑音訊內容變更保留 material ID 並只留下最新版待送操作；本機來源 SRT 抵抗較新遠端副本，並可提升 revision。

## 對外介面

- `FolderImportReconciler.reconcile()` → `FolderReconciliationResult`，回報音訊新增／更新／rename 沿用／重複、字幕新增、待下載、歧義、失敗與來源缺席數。
- `FolderReconciliationRepository.listFolderSources(bindingId)` → 本機來源記錄。
- `FolderReconciliationRepository.saveFolderSource(...)` → 寫入/更新 account-scoped source mapping。
- `FolderReconciliationRepository.finishFolderScan(bindingId, inventoryPaths)` → 完整掃描完成後，只將本次 inventory 不含的舊來源標記缺席。
- `FolderReconciliationRepository.addToFolderPlaylist(...)` → 冪等加入固定來源 playlist；不因來源缺席移除 entry。

## 決策與限制

- scan 失敗時不呼叫完成掃描狀態更新；未完整 inventory 不得推導刪除。`pendingDownload` 保留來源存在狀態。
- rename 只在同一 binding 中找到唯一的舊缺席路徑及相同 SHA-256 時沿用 `materialId`；多候選視為歧義並依來源建立獨立 material，符合 ADR-020。`FolderEntry` 沒提供穩定 file resource ID，故無法證明同內容新檔究竟是 rename 或新來源；見 ADR-028，此為已記錄限制。
- late SRT 在下一次 reconcile 匯入。字幕候選歧義跳過；已選 manual track 的 basename 優先，自動配對不可覆蓋手動選取；相同 basename + 原始 bytes 不重複建 track。
- **遠端 playlist/folder metadata 尚未實作。** 現有 `SqliteSyncOutbox.claimNext` / `CloudSyncCoordinator` 僅派送 material；此 WP 沒有新增無消費者的 outbox 操作，亦未連 Firebase、建立雲端資源或產生費用。需要核准 playlist schema / Rules / transport 後再補。
- 只使用 Fake Gateway 與合成 bytes，未選取真實 iCloud 資料夾；WP-11 的 native folder permission / iCloud placeholder OS smoke 狀態不因本地測試改變。

## 測試與建置

- `dart format --output=none --set-exit-if-changed .`：PASS（82 files，0 changed）。
- `flutter analyze`：PASS（No issues found）。
- `flutter test`：PASS（109 tests）。新增 WP-12 6 項：late SRT/reopen + playlist/material outbox assertions、unique rename + favorite retention、ambiguous rename、scan failure、pending download、v5→v6 migration。
- `flutter build macos --release`：PASS，產物 `build/macos/Build/Products/Release/english_learning_player.app`。
- `flutter build ios --simulator --debug`：PASS，產物 `build/ios/iphonesimulator/Runner.app`。
- `flutter build apk --debug`：預設 Android Studio JDK 25 首次 FAIL（Gradle 回報 `25.0.4`）；使用既存 `/tmp/wp11-flutter-config`（`XDG_CONFIG_HOME`，JDK 17）重跑 PASS，產物 `build/app/outputs/flutter-apk/app-debug.apk`。本次未寫入全域 Flutter 設定。建置保留 NDK 26.3 vs plugins 建議 27.0 warning，沒有改動 Android NDK 設定。
- `git diff --check`：PASS。
- 未執行真實 iCloud 授權/placeholder、真機播放或遠端 playlist metadata；後者目前缺少已核准 transport/schema，標 BLOCKED。

## 修改檔案

- `lib/core/db/local_database.dart`
- `lib/features/library/material_repository.dart`
- `lib/features/library/data/sqlite_material_repository.dart`
- `lib/features/library/services/folder_import_reconciler.dart`
- `lib/features/library/folder_source_view_model.dart`
- `lib/features/library/folder_source_panel.dart`
- `test/features/library/folder_import_reconciler_test.dart`
- `docs/02-domain-models.md`
- `docs/07-icloud-folder-sync.md`
- `docs/11-work-packages.md`
- `docs/12-decisions-and-risks.md`
- `docs/README.md`

## 2026-11-27 使用者回報修正

- 教材庫子資料夾頁面新增「匯入媒體至此資料夾」；透過既有 `libraryImportProvider` 執行媒體與 SRT 匯入，回報複製進度，完成後把新教材加入目前資料夾。原有「從教材庫加入教材」仍可選取已存在的教材。
- macOS 教材庫「＋ → 匯入資料夾」在授權及初次 inventory 完成後顯示資料夾名稱與檔案數；授權/掃描錯誤使用現有錯誤訊息顯示。避免使用者點擊後沒有可見回應。
- 資料夾來源選取只在 macOS 啟用；Android、iOS、Web 顯示「匯入資料夾（僅 macOS）」，點擊會提示限制及可用的「匯入媒體」方式。Web 維持 WP-17 手動檔案匯入契約。
- Widget Tests：新增子資料夾直接匯入後的歸類驗證及 macOS 「＋ → 匯入資料夾」成功回饋測試；相關 widget tests 9 項通過。

## 2026-11-29 既有分類與教材合併

- 逐層沿用唯一匹配的分類。既有教材須在對應分類內且原檔名、媒體格式及 SHA-256 一致才自動沿用原 ID。子分類掛在來源根目錄下。
- 多候選或同名異內容暫停該項匯入。來源管理提供可選候選、略過來源檔或另外匯入。Schema v17 用帳號及來源命名空間保存決定，並保留安裝版本既有的來源 catalog。
- 回歸涵蓋手動分類及同名旁支、原教材標題已重命名時補字幕、v16 升級、選擇持久化、切換來源及同名異內容處理。
- 驗收：本次 5 個 Dart 檔 `dart format --output=none --set-exit-if-changed <files>` PASS；全專案格式檢查 FAIL，Dart formatter 指出另有 `sqlite_material_repository.dart` 與 `library_material_list.dart` 需要格式整理（這兩個檔案於工作期間由其他修改變更，未碰觸）。本次 5 個檔案 `dart analyze <files>` PASS；全專案 `flutter analyze` FAIL，只有 `playback_history_provider.dart:5` 的未使用 import 警告（非本次修改）。相關 widget tests PASS（9 tests）；全量 `flutter test` FAIL（245 passed、4 skipped、既有 T-FOLDER-08 1 failed）。T-FOLDER-08 的 busy transition mismatch 已在 WP-22 交棒記錄及先前基線重現，不屬本次兩項 UI/匯入修正。

## Stage 3 重驗

- 啟動還原授權、重新掃描、FSEvents 防抖通知及 App 執行期間每五分鐘的補掃，均以完整 inventory 執行本機 reconcile。同一畫面的請求依序執行，解除授權會取消排隊的掃描並等待當輪結束。非預設帳號使用各自的授權鍵。
- 字幕限定與音訊位於同一子目錄。暫存副本用畢會回收。相同教材在同一輪最多被一個新路徑當作改名來源。
- 正常 Riverpod 入口的測試使用 SQLite、帳號私有媒體與 fake folder gateway。已驗證還原授權後自動匯入、監看後補字幕、同名子目錄隔離、兩筆教材各有一筆 outbox、暫存回收。
- 前次交接的 BLOCKED 項：iCloud 教材經原生掃描到實際播放仍缺端到端合成教材驗收；遠端 playlist／folder metadata 現由 `libraryChanges` 管理。

## 2026-12-06 本機來源增量更新

- 同路徑媒體內容變更沿用原 material ID，以 account transaction 替換 asset 引用並排入最新版 outbox；不新增教材，也不改播放進度、收藏、資料夾或學習紀錄。來源不再列出時仍不刪遠端項目。
- SRT 加入本機 `is_source` 標記與 v30→v31 migration；已存在的來源 playlist 會回填其 SRT source marker。來源端不接受 Firebase pull 覆蓋；遇到遠端較高 revision 時本機 bytes 保留、revision 遞增到高於遠端並再排上傳。非來源裝置仍依遠端更新。
- 驗證：`flutter analyze --no-pub` 無問題；`folder_import_reconciler_test.dart` 18 passed；`standalone_subtitle_file_repository_test.dart` 3 passed（包含 v30→v31 資料保留）；Cloud Sync Coordinator 17 passed；Catalog Projector Node 5 passed；格式與 `git diff --check` 通過。
- Architecture Gate：PASS_WITH_WARNINGS、0 blockers、13 warnings。警告是相關 repository/reconciler/schema 方法增長；未確認新增依賴方向違規或 import cycle。已審查，保留在各自負責的 SQLite transaction / folder reconcile 中。
- 已修通 Emulator 連接埠：採用 firebase-tools 15.38.1 與獨立 demo ports（Auth 9098、Firestore 8081、Storage 9198、Functions 5002）。`npm run test:firebase`：40 Node tests passed、1 個 projector test 在 default-off 常規階段略過；Flutter Emulator transport 5 passed；獨立啟用快照的 material create/update trigger 1 passed。
- 2026-12-06 正式部署後查核：五個 `projectCatalog*` Functions 均為 ACTIVE，`ELP_ACCOUNT_SNAPSHOT_ENABLED=true`。快照會在後續來源文件上傳時自動更新；本次沒有對正式教材或帳號快照寫入測試資料。
- 檢查：`flutter analyze --no-pub` 無問題；Architecture Gate PASS_WITH_WARNINGS、0 blockers、13 warnings；`git diff --check` 通過。
- 前次 WP-12 驗證紀錄：Dart 格式、Flutter Analyze、Flutter Test 全量 115 項，其中 Library 專項 20 項均通過；這不代表本次新增的 Firebase Emulator projector Ready 路徑已通過（見下方 2026-12-06 驗證結果）。
