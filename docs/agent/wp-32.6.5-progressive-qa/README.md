# Player V2.4 — Instant Open & Progressive Loading
2026-12-03

- ProgressivePlaybackLoader：本機字幕優先、音訊與字幕獨立準備、遠端進度在恢復前合併、AI 教材在字幕驗證後獨立同步。保留 legacy loader。
- PlayerPage 保留骨架、真實字幕下載階段、局部重試；音訊失敗保留字幕，教材支援唯讀瀏覽，音訊尚未就緒時禁止原音定位與播放。
- Firebase runtime 同教材 single-flight；雙語 SRT 同 digest 單次下載，保留大小、SHA-256、manifest 與權限檢查。
- 已顯示的本機字幕不在播放中強制替換；遠端新版本於下一次新播放工作階段採用。帳號切換丟棄舊結果。
- openTimingsMs 為本機開啟各階段觀測資料，不上傳 telemetry。

## 驗收
- Round 1：Chromium 5 情境、11 PNG、0 JS error。正常播放器 90 logical px，音訊錯誤 111 px。合成資料延遲：字幕 2202 ms、音訊 4902 ms、教材 6204 ms；快取字幕 1 ms；音訊先完成 1602 ms、字幕 4902 ms。
- Round 2：重新編譯、5 情境、11 PNG、0 JS error；全部播放器高度 90 px。目視確認錯誤提示移至播放器上方、重試圖示對比改善、音訊已就緒時下載文案正確。不再增加設計迭代。
- 全量回歸發現帳號切換後舊頁面出現無限 loading，已加 route scope guard，顯示帳號已變更並隱藏舊內容。修復後重跑全部 91 項 Player 測試。
- 全量回歸六批次涵蓋 71/71 測試檔；564 PASS、5 既有 Firebase Emulator SKIP、0 FAIL。Flutter Analyze 0 issues；Git diff check PASS；原有 Golden 全部通過，不更新基準。
- Release：修正帳號切換後重新編譯 QA 入口，5 情境、11 PNG、0 JS error、所有播放器仍為 90 px。此為發布重驗，不是第三輪設計。
- Production：正式 Hosting build script 成功，入口 lib/main.dart；以獨立 Chromium localhost 測試正式產物 HTTP 200、版本化 Bootstrap 與 JS HTTP 200、0 瀏覽器錯誤。SHA-256 與測試清單見 release/release-report.json。
- 測試環境含先前並行的音訊修正，未移除其他工作；尚未 commit 或 deploy。真實 Firebase 登入／教材下載速度、實體 iPhone、5 項選用 Emulator 測試不在此次通過範圍。既有 flutter_tts Wasm 警告仍存在，JS build 成功。
- 磁碟空間不足風險仍存在，未停止其他程序或刪除使用者資料。效能數據為合成延遲／狀態更新，不代表真實 Firebase 或首次渲染時間。

## 重現
```sh
flutter build web --no-pub --target tool/web_player_visual_qa.dart --output /tmp/elp-v24-browser
PLAYWRIGHT_MODULE=/path/to/playwright node tool/web_progressive_workspace_qa.cjs
flutter test --no-pub test/features/player/progressive_workspace_test.dart test/features/player/material_playback_service_test.dart
```
