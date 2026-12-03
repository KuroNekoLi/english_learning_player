# WP-32.6.3 — Contextual Learning Bottom Sheet (Player V2.2)

日期 2026-12-03；基底 main / 154f302；未 commit、未部署 Hosting。
## 驗收
| 項目 | 證據 |
|---|---|
| 01 共用 Bottom Sheet | ContextualLearningSheet / LearningNotesPage；DraggableScrollableSheet 55/72/95% |
| 02 四類教材 | validated cue index -> vocabulary/expression/grammar/sentenceAnalysis；Web list 四項 |
| 03 底線 | T-LC-05 點擊跨 cue span，精確 occurrence；長按字典保留 |
| 04 本句教材數量 | 直接清單，不經 PopupMenu；固定 cue、原句摘要 |
| 05 播放狀態 | 原暫停／播放保存、無 Seek、原音回復、TTS stop、外部播放權限撤銷 |
| 06 跟隨狀態 | 不改 item 高度、不重建 list；100/500/1000、manual offset 保留 |
| 07 Level 2 / 3 | 完整解析跳至對應 Tab、定位原文；背景 transcript 停止捲動 |
| 08 既有學習功能 | 共用原音、字典、收藏、朗讀、例句、學習狀態，原驗證/權限不變；TTS fake 測試通過 |
| 09 專項／回歸 | 12 專項 PASS（含 1 改寫既有測試），全套 552 PASS、5 既有 SKIP、0 FAIL；Analyzer 0 issues；format 330 檔；原 11 Golden PASS |
| 10 Web | Chromium 138.0.7204.49 實際 Web JS 隔離 fixture，3 viewport、12 PNG；實體 iPhone unavailable，實機待驗 |

## 真實瀏覽器證據
| Viewport | 初始 Sheet px | 展開 px | 恢復位置 | JS error |
|---|---:|---:|---:|---:|
| 393×661 light | 475.92 | 627.95 | 62000 ms | 0 |
| 390×650 dark | 468 | 617.5 | 62000 ms | 0 |
| 320×600 light | 432 | 570 | 62000 ms | 0 |

Browser touch simulation 實際點擊播放、badge、文法、展開、關閉、完整解析。確認播放中開啟暫停、關閉恢復、無 Seek、同一 cue geometry 與 transcript height/y 不變。人工由代理檢視瀏覽器截圖，包含清單、文法、展開、完整文法 Tab。Fixture 使用真實 PlayerPage 及 validated 合成教材與 FakeAudioEngine；不連 Firebase 或實際音訊。
[截圖總覽](index.html) · [幾何量測](browser-measurements.json)

## 重現
```sh
flutter build web --no-pub --target tool/web_player_visual_qa.dart --output /tmp/elp-wp3263-browser
PLAYWRIGHT_MODULE=/path/to/installed/playwright node tool/web_contextual_learning_qa.cjs
```
正式 Production JS Release Build：PASS；main.dart.js SHA256 2fccc4e2cc0de3a10c15621af77f8b8714a7cbb0d37650892a13762813e250b7。
既有 flutter_tts WebAssembly dry-run 警告未處理；未改動 Schema、Drift、Firebase、AudioEngine。真實 iPhone、正式登入/真實音訊、原生 TTS/媒體鍵與完整無障礙驗收仍待執行。工作樹原有 test/features/sync/failures/ 暫存圖保持不動。未 commit、未部署。
