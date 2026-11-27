# WP-28 本機資料權威與 Repository 收斂

依 [ADR-040](../12-decisions-and-risks.md) 沿用帳號範圍的 Drift `LocalDatabase` v14。Android、iOS 和 macOS 使用既有原生 executor，Web 使用既有 Wasm adapter。各功能經由 Repository 讀寫帳號資料庫，Firebase 傳輸完成後由相同 Repository 或資料層合併遠端結果。

| 資料 | 本機儲存及讀取 | 跨裝置或衍生資料 |
|---|---|---|
| 查詞內容 | `dictionary_words` 保存已查過的 API DTO。有效命中使用 SQLite，缺少或無法解析才向 API 取資料並回寫。 | 查詢中的 Future 合併同詞請求。快取按本機帳號隔離，保留舊有效詞條，沒有 TTL 或自動更新。 |
| 單字庫與原句 | `dictionary_saved_words` 保存收藏、舊版快照與刪除狀態，`dictionary_word_contexts` 保存多段原句。Repository 在同一交易讀兩者，再組成單字詳情。 | 維持既有收藏 revision、待送狀態和原句追加。原句是收藏當時的快照，原始字幕由教材管理。 |
| 教材、資料夾與清單 | `materials` 和 `media_assets` 保存教材身分及私有媒體副本參照。`library_changes` 保存 App 分類、歸屬、改名及刪除的最新欄位版本。 | `LibraryStructure` 由欄位版本產生資料夾階層及教材可見性，屬於可重建投影。雲端以 revision 和 op ID 合併，來源掃描資料及授權留在本機。 |
| 續播與播放紀錄 | `playback_resume_state` 保存每份教材可立即使用的本機位置。首頁最近一筆與播放紀錄共用相同排序。 | `playback_progress` 保存已確認的 canonical revision，`progress_conflicts` 保留候選。播放中的即時位置由 AudioEngine 提供。 |
| 字幕與句子收藏 | `subtitle_tracks` 保存原始 SRT、選軌與偏移。`subtitle_cues` 保存解析結果，`bookmarks` 保存書籤錨點及快照。 | 解析與跨語言對齊可重建。收藏快照應保留，支援原始字幕修訂後重新定位。 |
| 同步與裝置狀態 | `sync_outbox`、各實體待送欄位及重試狀態支援重開後接續。同步同意保存於 `sync_preferences`。 | 佇列描述待送操作。傳輸百分比、選單開啟狀態及當前字幕顯示由工作階段或 UI 管理。登入憑據與原生資料夾書籤由既有平台機制管理。 |

## 實作範圍

- `dictionary_repository.dart` 快取只在資料缺失或解碼失敗時呼叫 API。同詞請求共用一個 Future，DB 寫入錯誤直接交回呼叫端。
- `firebase_sync_dependencies.dart` 使用與教材庫、單字庫及播放器相同的帳號 Repository。以 `ProgressRepository` 契約注入 Runtime。收藏變更在等候 Repository 後核對帳號與雲端 UID，拒絕已失效的請求。
- `sqlite_library_changes.dart` 讀取帳號欄位版本，由 `LibraryStructure` 提供名稱覆寫及刪除狀態給本機教材與雲端目錄。教材清單在一筆 SQLite 讀取交易取回欄位版本、教材及字幕摘要。
- `sqlite_playback_resume_state.dart` 以最近播放列表查詢取最新一筆。同時間依教材 ID 排序，既有續播及進度同步衝突契約繼續適用。

本次 schema 仍為 v14。正式 Firebase 文件契約沿用既有實作。將來若要記錄每次播放事件或每日複習作答，需另外定義事件、保留週期及同步範圍。

## 驗收矩陣

| 案例 | 自動驗證 |
|---|---|
| T-SSOT-01 有效快取重開後離線命中，另一個本機帳號未命中 | `dictionary_repository_test.dart` |
| T-SSOT-02 等候期間切帳號拒絕舊的收藏命令，唯讀帳號無法開始收藏寫入 | `word_bank_account_test.dart` |
| T-SSOT-03 另一端接收改名及刪除，本機教材與雲端目錄得到相同投影 | `firebase_emulator_transport_test.dart` |
| T-SSOT-04 相同時間的教材，首頁最近播放與歷史查詢使用相同排序 | `progress_sync_test.dart` |

## 實際結果（2026-11-27）

- PASS：全專案格式檢查（258 檔無變更）、`flutter analyze --no-pub`、SSOT 相關 Flutter 測試（53 項）。
- PASS：Firebase demo Emulator 規則測試 12 項，單字庫及資料夾兩組跨裝置測試。
- PASS：`flutter build web --no-pub` 產出 JavaScript 版。Wasm 試編譯仍回報 `flutter_tts 4.2.5` 的既有 JS interop 警告。
- FAIL：全套 Flutter 測試 260 項通過、4 項略過、1 項失敗。唯一失敗為 `T-FOLDER-08`，預期一次掃描，實際兩次。基準 `d80e769` 的全套測試重現同一斷言（255 項通過、4 項略過、1 項失敗）。
- 實機、瀏覽器操作及正式 Firebase 跨裝置驗收未執行。
