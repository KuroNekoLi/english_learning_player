# 獨立 SRT 全量同步 — 暫停交棒

日期：2026-11-28
分支：`codex/icloud-folder-full-sync`
基準：`2410c1a 同步 iCloud 的影音與字幕教材`
狀態：進行中；使用者要求暫停。所有本輪程式碼尚未 commit，沒有 push。

## 已完成

- 新增 `StandaloneSubtitleFile` 與 `StandaloneSubtitleFileRepository`，以本機帳號 scope、folder binding、完整相對路徑及 SHA-256 保存原始 SRT bytes。
- Drift schema v16 新增 `standalone_subtitle_files`；v15→v16 migration 僅新增表與索引，不改既有教材/媒體/字幕軌。
- Folder reconciler 對每份可讀 SRT 匯入獨立來源記錄；不要求有配對影音或能被 SRT parser 辨識。相同 binding/path/bytes 重掃冪等，內容改變時 revision 遞增並排 outbox。獨立 SRT outbox 排在大媒體工作之前。
- 新增 Firebase standalone SRT 同步服務：Storage 使用 owner 私有、SHA-256 定址物件；Firestore 保存來源 binding、相對路徑及版本資訊；接收端驗證路徑、長度與 SHA-256 後寫回本機帳號資料庫，不排回傳工作。
- Firestore/Storage Rules 新增獨立 SRT 的 owner/read-only 隔離與不可刪除限制。尚未部署正式 Rules。
- 更新 `docs/06-cloud-sync.md`、`docs/07-icloud-folder-sync.md` 並新增 ADR-042。

## 驗收結果

- `flutter analyze`：PASS（無 issues，完成於 2026-11-28 本輪程式修改中）。
- `dart format --output=none --set-exit-if-changed .`：PASS（264 files，0 changed；之後只有一處測試 assertion 編輯，尚未再跑全 repo format check）。
- 針對性 Flutter tests：PASS，15 個測試通過；包含 reconciler、獨立 SRT repository、v15→v16 migration。
- `npm run test:rules`：PASS，14/14 Firebase Emulator Rules 測試。
- `npm run test:firebase` 首輪：Rules 14/14 PASS；Flutter integration 在既有 progress test 的 revision assertion 失敗（預期 1、實際 2）。已將該 assertion 和後續 observed revision 更新為 2，因該測試先前已同步一筆 checkpoint。
- 重跑 Firebase transport integration 時，使用者要求停止；測試收到 SIGINT，未完整結束，因此整合驗收標為 BLOCKED/未完成。中斷前 log 顯示沒有完成整個 integration suite，不得將其標為 PASS。
- 測試中留下的 Firestore Emulator process PID 39646 已停止。沒有啟動或部署正式雲端資源；未 push。

## 尚未完成

1. 重新跑 `dart format --output=none --set-exit-if-changed .`、`flutter analyze`、`flutter test`。
2. 重跑 `npm run test:firebase` 至完整 PASS；檢查端到端 standalone SRT 斷言、Firebase Functions 的測試錯誤及 progress conflict assertions。
3. 審查 `.serena/` 未追蹤目錄來源；不要自動加入 commit。暫停時 `git status` 顯示它為 untracked，本輪未改動或清除。
4. 完成正式 Firestore/Storage Rules 部署前，先確認 Firebase CLI project 仍是 `english-learning-player-auth`，再部署 Rules；本輪尚未部署。
5. 以現有單一 macOS debug App 進行 hot restart，確認 v16 migration；使用者已授權來源資料夾需完整同步，需重掃全部 SRT，觀察 standalone SRT outbox 完成數量與失敗項目。不要再啟動額外 App instance。
6. 確認正式同步完成/待傳筆數與實際來源 SRT 數；再做最後 diff review，建立獨立繁體中文 commit。不要 push，除非使用者另行要求。

## 暫停時工作樹

本輪修改仍在工作樹（未提交），包括 DB/repository/reconciler、outbox/coordinator、Firebase transport、Rules、測試及上列文件。第一批 `2410c1a` 是已提交基準，未改寫。暫停前未部署正式 Rules，也未執行資料庫 hot restart 或新程式正式雲端上傳。

## 恢復後進度補記（2026-11-28）

以下狀態取代上面「尚未完成」中的舊驗收資訊：

- `dart format --output=none --set-exit-if-changed .`：PASS，264 個 Dart 檔案、0 個需格式化。
- `flutter analyze`：PASS，無問題。
- `flutter test --reporter expanded`：PASS，270 passed、4 skipped。
- `npm run test:rules` 與 `npm run test:firebase`：PASS；Firebase Emulator Rules 14/14、transport integration 4/4。
- 正式 Firebase 專案已部署 `firestore:rules,storage`，沒有建立新資源或調整帳單。
- iOS Release build v2 已簽章、驗證並安裝到已配對 iPhone。唯讀檢查顯示該帳號有 119 筆 cloudReady 教材、44 筆本機 SRT，outbox 有 243 筆 progress queued，未見 standalone subtitle 的 `firebase_http_403`；這不是實際下載新教材的端到端驗收。
- Mac 本機來源目前有 190 筆 standalone SRT；部署後 67 筆已完成，122 筆仍為 `firebase_http_403`，另有 1 筆 leased。metadata 對照本機 Rules 條件皆通過；被拒的實際 HTTP endpoint 尚未辨明，不能宣稱這批來源已同步完成。
- 帳號同步頁現已允許 busy 時返回，`_run` 會暫時 keep-alive autoDispose ViewModel。`account_sign_in_test.dart` 增加 route-pop while pending action 測試；該測試與全量測試均 PASS。這只保證 App process 還在執行時可離開頁面並繼續，不等於 OS 終止 App 後持續傳輸。
- `docs/06-cloud-sync.md` 與 ADR-043 已記錄 WorkManager／iOS Background URLSession 的後續原生背景傳輸方案與限制。該方案尚未實作或實機驗收。

本次上述程式與文件仍未 commit/push；`.serena/` 仍為未追蹤目錄並保留。請完成 Mac `firebase_http_403` 的 endpoint 定位及正式 iPhone 雲端下載驗收後，再獨立繁體中文 commit；若要要求 App 被 OS 關閉時仍下載，另開 Android/iOS 背景傳輸工作包。
