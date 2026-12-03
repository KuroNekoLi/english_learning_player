# WP-32.6.2 — Player UI/UX V2.1 Mobile Density Optimization
2026-12-03

六個目標：預設精簡、字幕可視區增加、Card 重整、頂部壓縮、漸進揭露、實際手機 Web 截圖驗收。
前五項已實作；第六項已完成 Chromium 真實瀏覽器的手機 viewport 模擬，實體 iPhone 不可用（devicectl 顯示 unavailable），因此實機 Safari 未驗收。

## 實測
Chromium 138.0.7204.49，隔離 localhost Web Release Build，使用真正 PlayerPage、原始 UI 元件、FakeAudioEngine 與已驗證合成教材。沒有讀寫 Firebase、真正音訊或使用者佇列。正文採使用者截圖所提供的短句作視覺 fixture，其他上下文為合成。非真實 BBC 文章完整內容。

| Viewport | 模式 | 頂部 | 字幕 | 播放器 | Active cue |
|---|---|---:|---:|---:|---:|
| 393×661 | 精簡淺色 | 136 | 424 | 100 | 126 |
| 393×661 | 展開淺色 | 136 | 359 | 165 | 126 |
| 390×650 | 精簡深色 | 136 | 413 | 100 | 126 |
| 320×600 | 精簡淺色 | 136 | 363 | 100 | 172 |

全部單位 logical px；另有 1px 分隔線。393×661 精簡比同版本展開字幕可視高度增加 65px / 18.1%，播放器減少 39.4%。字幕區占 64.1%，未達原先 68% 理想值，保留三列主要操作與觸控區。所有 active cue 完整位於 viewport。瀏覽器 JS error 0；手動展開後重載保留偏好。
- [四張瀏覽器截圖與數據總覽](index.html)
- [原始量測 JSON](browser-measurements.json)
- 541 Flutter PASS、5 SKIP（既有 Emulator 專項）、0 FAIL；format 329、analyze 無問題。既有 11 Golden 全數通過。

## 重現
```sh
flutter build web --no-pub --target tool/web_player_visual_qa.dart --output /tmp/elp-v21-browser-qa
PLAYWRIGHT_MODULE=/path/to/installed/playwright node tool/web_player_visual_qa.cjs
```
可設定 CHROME_PATH、ELP_QA_BUILD、ELP_QA_OUTPUT。使用既有本機 Playwright，不新增產品依賴。工具 entrypoint 不可發布至正式 Hosting。Production Build 必須使用 tool/build_firebase_web.sh 原本入口。
待驗：實體 iPhone Web（Chrome/Safari 的真實動態 viewport、安全區、文字縮放、播放、精聽及真實教材）；本次不自行部署、不 commit。

Production JS Release Build：PASS（正式入口 lib/main.dart）；main.dart.js SHA-256：28124c85dedd4e27793ba29e262686190402a79fe0d2fd3c4167cfeb28d00336。flutter_tts 既有 Wasm 警告；沒有執行 Hosting deploy。
