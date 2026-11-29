# WP-23 教材庫歷史與字幕可見性交棒

日期：2026-11-27。狀態：本機實作完成；Web build 成功。未做真機人工驗收。

## 範圍與行為
- 原生與 Web 教材庫新增「播放紀錄」頁；每份教材展示最近一次保存位置與時間，按最近播放時間由新到舊排序。點選紀錄直接開啟 Player 並自動續播。
- 歷史資料沿用 `playback_resume_state`，資料模型是一個 owner/material 一筆，不是所有播放 session 的逐次事件。移除或目前帳號不可見的教材會從頁面過濾。
- `LearningMaterial.subtitleTracks` 增加輕量摘要（languageTag/sourceName/isSelected）。本機 Repository 以 owner 範圍批次讀取字幕 metadata，避免列表逐項查詢，也不讀取字幕 cue/body。
- Library item 將摘要與原有下載/同步狀態一同顯示；`尚無字幕` 明確指出空軌狀態。
- 原生、Web、資料夾教材列表提供「全部教材/依字幕分類」切換。原生也在同一個顯示選單提供清單/網格切換，節省窄螢幕工具列空間。開啟分類後以有字幕/無字幕兩組清單呈現，並保留資料夾、匯入中及待下載教材。
- 不新增套件、資料表、migration 或雲端契約。

## 主要檔案
- `lib/features/player/playback_history_provider.dart`
- `lib/features/player/widgets/playback_history_page.dart`
- `lib/features/progress/data/sqlite_playback_resume_state.dart`
- `lib/features/library/material_repository.dart`
- `lib/features/library/data/sqlite_material_repository.dart`
- `lib/features/library/widgets/library_material_list.dart`
- `lib/features/library/widgets/library_subtitle_grouping_menu.dart`
- 原生/Web/資料夾入口、測試與 docs/05、docs/11、ADR-038。

## 驗收
- `test/features/progress/progress_sync_test.dart`：最近教材排序、限制筆數。
- `test/features/library/audio_import_test.dart`：字幕匯入後 repository list 含軌道摘要。
- `test/features/library/library_material_list_test.dart`：字幕語言/來源及已選用標記直接顯示、字幕分組、選單操作，以及深色/窄寬/2 倍文字縮放。
- `test/features/player/playback_history_list_test.dart`：歷史列展示恢復位置，點擊觸發對應播放 callback。頁面將這個動作連到 `PlayerPage(autoplay: true)`，Player 啟動流程沿用既有 resume checkpoint。
- `dart format --output=none --set-exit-if-changed .`：PASS，254 files、0 changes。
- `flutter analyze --no-pub`：PASS，No issues found。
- 針對性測試四檔：PASS。
- `flutter test --no-pub --reporter compact`：FAIL，250 passed、4 skipped、1 failed。唯一失敗為已在 WP-22 交棒記錄的 `T-FOLDER-08 watch notifications schedule a full rescan`；未修改該同步行為。
- `flutter build web --no-pub`：PASS，`build/web` 產出。Wasm dry run 仍報告既有 `flutter_tts 4.2.5` JS interop cast 不相容警告，非 JS build 失敗。
- Android/iOS/macOS build 與實機驗收本次未執行，故不標記 PASS；本次僅改共用 Dart/UI 與 Drift 查詢，沒有新增平台 plugin/API。

## 已知界線
- 播放紀錄展示本地每教材最近 checkpoint；同步進度是否存在仍由 WP-21 既有授權/網路/outbox 流程決定。沒有播放事件分析資料。
- 手動/自動字幕選擇、offset、原始 SRT、同步狀態及教材刪除隔離皆保持原契約。
- 平台 UI 共用 Flutter code；未執行的平台 build 或實機測試不得標註 PASS。

## 2026-11-29 播放紀錄單筆與多筆刪除

播放紀錄每列提供「刪除紀錄」，也可開啟「多選」後一次移除。Schema v18 在帳號 SQLite 中保存本機隱藏標記，最近播放列與歷史共用同一查詢。播放進度、收藏及同步中的進度不受影響。遠端進度更新不會復原隱藏項目，在此裝置再次播放後會重新出現。

## 2026-11-30 教材庫多選刪除

原生與 Web 的教材庫首頁及資料夾頁共用「刪除所選」。確認後一次寫入目前帳號的教材刪除標記，沿用既有同步契約。取消時保留勾選，遇到不屬於目前帳號的教材會整批停止。此操作保留媒體檔與學習紀錄。

- 格式檢查、Flutter Analyze、Flutter Test（287 通過、4 跳過）、Firebase Emulator（14 項規則、4 項整合）與 Web JavaScript build 均通過。
- Web build 仍顯示既有的 `flutter_tts` Wasm 相容性警告。本次未做真機或正式環境驗收。
