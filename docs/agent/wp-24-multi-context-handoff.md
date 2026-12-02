# WP-24 單字庫多段原句與雲端回填

狀態：程式與 Emulator 驗收完成；正式 Rules 部署及真實帳號回填未執行。此工作包將 WP-20 的單一原句契約擴充為同帳號多段快照。依 [AGENTS.md](../../AGENTS.md)、[WP-20 規格](wp-20-word-bank-original-context-spec.md)、[雲端同步](../06-cloud-sync.md)、[資料模型](../02-domain-models.md) 及 [ADR-039](../12-decisions-and-risks.md) 實作。

## 使用者確認的行為

- 每個帳號只掃描自己本機資料庫中可用的字幕軌，不監聽整台裝置，也不將字幕全文上傳建立搜尋索引。
- 一個收藏詞可以保留多段原句。新字幕匯入、修改或雲端下載後，已收藏詞可在下一次單字庫同步週期補配。
- 英中配對採既有時間重疊與 offset 演算法；不依賴 SRT 序號。原句是收藏快照；原始字幕仍由教材／字幕儲存層管理。
- `kuroneko_li` 等唯讀登入只能取得 owner 已發布的 context，不能發布本機補回結果。

## 介面與資料契約

- `OriginalContextMatcher.match(words, tracks, materialTitles)` 是純 Dart Domain service。以完整英文 token 比對收藏詞，再用 `SubtitleAligner` 對同教材的 `en*` / `zh*` tracks，產生含 offset 修正音訊時間的 `OriginalWordContext`。
- `SavedDictionaryWord.originalContexts` 是按教材名稱、起始毫秒穩定排序並去重的快照列表；`originalContext` getter 保留舊 call site 相容。
- `WordBankRepository` 提供 `list`、`save`、`attachContext`、`backfillContextsFromSubtitles`、`pendingContexts`、`mergeContexts`、`acknowledgeContext`。方法依 repository 的 `ownerId` 讀寫 `dictionary_word_contexts`。
- Drift schema v14 新增 `dictionary_word_contexts` 及 `dictionary_context_scan_state`，對字幕 tracks/cues 的新增、更新、刪除用本機 trigger 標記掃描版本。migration 不修改既有收藏 payload。
- Firestore 的舊 `users/{uid}/wordBank/{word}` 保留 legacy 單句相容。新增 append-only `users/{uid}/wordContexts/{contextId}`：`{schemaVersion:1, ownerId, word, contextId, payload}`。ID 為 context dedupe key 的 SHA-256；create-only 重試需驗證已存在文件完全一致。讀取使用 cloud UID；發布只在有同步同意且非唯讀 owner 時執行。

## 雲端既有單句回填方案

Owner App 的同步先拉取 wordBank 和 wordContexts，再將 legacy 單句併入本機；接著以該 owner 本機已存在的字幕 cue 掃描收藏詞，把缺少的 context 以確定 ID 追加上傳。context 建立是冪等的，既有遠端 context 不覆蓋。讀取／寫入只經使用者已同意的既有同步路徑。

字幕可能比收藏或媒體同步晚到，所以 dirty scan state 即使沒有 pending wordBank 操作也會使同步執行回填。若 owner 裝置沒有字幕檔或字幕軌未下載，系統不會猜測內容；需先由 owner 匯入／下載該教材字幕。唯讀裝置的補配只在本機呈現，不寫雲端。程式碼驗收不得直接讀寫正式 Firebase 資料；正式回填須待新版 Rules 與 App 部署後由 owner 裝置同步。

### 遠端字幕版本取代

單字庫使用快照中已有的教材 ID，讀取同帳號已發布的字幕語言槽，校驗 SRT 內容和讀取期間的版本，再用現有時間對齊重新產生該教材的例句。只提供中文字幕的教材以既有英文音訊區間對齊新版譯文。Drift v19 以帳號及教材快取最新例句，沒有命中時也保留空結果，避免舊快照在離線、重開或下次同步時重新出現。單字收藏及其他教材例句仍保留。沒有教材音檔的裝置也可更新這份投影，唯讀帳號維持既有讀取權限。Firestore 的 append-only 契約沿用。

## WP-24 驗收

1. 一個詞在同/不同 SRT cue 出現多次，顯示多段且同 cue 重掃去重。
2. 同教材英中 cue 用 offset 後時間對齊，不以序號配對；沒有中文時保留英文句。
3. 字幕晚於收藏匯入時可補配；每個 account scope 只顯示自己的 contexts。
4. Drift schema v13→v14 保留舊單字資料；context 關 App 重開仍在。
5. Firebase 同帳號兩端同步多段；create-only 重試冪等；不相同 payload 的同 ID 回報碰撞。
6. Firestore Rules 允許 owner create/read，授權 reader read，拒絕 reader write、其他 UID、匿名、更新與刪除。
7. `dart format`、`flutter analyze`、`flutter test` 及 Firebase Emulator Rules 測試實際執行並記錄結果。生產 Rules 部署、真實帳號回填及跨裝置驗收分開列為後續人工部署項。

## 本次實作檔案

- Domain：`lib/features/dictionary/domain/original_context_matcher.dart`、`dictionary_word_normalizer.dart`、`saved_dictionary_word.dart`、`original_word_context.dart`。
- Data：`lib/features/dictionary/data/word_bank_repository.dart`、`firebase_word_bank_sync.dart`、`lib/core/db/local_database.dart`。
- UI：單字詳情多卡片與已收藏詞補加當前句。
- Security：`firestore.rules`。
- Tests：Domain matcher、repository/migration/reopen/account scope、Firebase Emulator word context rules 與同步。

生產 Firestore Rules 尚未部署；請先用 Emulator 驗收，另由使用者授權後再部署。WP-24 完成後不自動進入其他工作包。

## 實際驗收結果（2026-11-27）

- 全專案 `dart format --output=none --set-exit-if-changed .`：PASS，257 files，0 changed。
- `flutter analyze --no-pub`：PASS，無問題。
- `flutter test --no-pub`：FAIL，255 passed、4 skipped、1 failed。唯一失敗為未改動模組 `test/features/library/folder_source_view_model_test.dart` 的 T-FOLDER-08；測試觀察到兩次全量掃描事件，預期一次。此缺陷不在 WP-24 修改範圍。
- 單字原句 matcher 與 repository / migration / reopen 測試：PASS，8 tests。
- `npm run test:rules`：PASS，12/12 Firestore/Storage/Auth Emulator tests；新增 reader 僅讀、owner append-only、跨 UID/匿名拒絕案例通過。
- WP-24 專屬雙端 Firebase Emulator 測試：PASS。測試以一端發布 legacy 單句，另一端準備字幕 cue，拉取後補出兩句、冪等發布並同步回第一端。
- 完整 `npm run test:firebase`：FAIL。Rules 12/12 通過，WP-24 單字庫 Emulator 案例通過；另一個未改動的 progress 整合案例在 `firebase_emulator_transport_test.dart` 581 行觀察 revision 2、預期 1。需要另行調查 WP-21/進度測試，不歸入本 WP。
- 未連接或寫入正式 Firebase，未部署 Rules。正式回填仍需先部署 Rules，再更新 owner App，讓已同意同步且有字幕檔的 owner 裝置執行一次同步；唯讀 reader 不回寫。
