# WP-32.6.4 — Player UI V2.3 Minimal Reading Workspace
日期：2026-12-03；基底 main/e1e2560。未 commit、未部署。開始時工作樹已有獨立教材重構及暫存 Golden 差異圖；未覆寫其 domain/page/test/fixture。

## 三輪設計驗收
每輪為 4 種實際 Chromium viewport × 6 個畫面（逐句閱讀、語言、進階播放、即時學習、單字、文法），共 72 張 PNG。隔離 fixture 使用真實 Flutter PlayerPage、合成教材、FakeAudioEngine；第二及第三輪加入真正導航返回箭頭、長標題。非正式站登入或真實 iPhone。
- R1：雙層 Header、語言 Dropdown、播放設定 Sheet、固定 control slots。問題：窄螢幕狀態換行，時間與速度接近，翻譯下方留白略少。393×660：92/479/88px。
- R2：時間列保留 Semantics，取消多餘可見狀態字；翻譯後底部空間、倍速分隔、底部 2px 留白；沉浸閱讀及退出；長標題與返回箭頭。問題：三主 Tab 過於集中。393×660：92/477/90px。
- R3：正常寬度三 Tab 等分，字幕設定固定右側；窄寬／大字體允許 Wrap，選中狀態明確。第三輪後停止設計迭代。檢視淺／深色、320px、Level 2、Level 3 與播放設定截圖。

## 最終數據（logical px）
| viewport | Header | 字幕 | player | JS error |
|---|---:|---:|---:|---:|
| 393×660 light | 92 | 477 | 90 | 0 |
| 390×650 dark | 92 | 467 | 90 | 0 |
| 320×600 light | 92 | 417 | 90 | 0 |
| 900×640 light | 92 | 457 | 90 | 0 |
另有 1px 分隔。393×660 占比 72.27%；原估計 416px，增加 61px（14.7%，非同 fixture 舊版實測比較）。V2.1 的 393×661 隔離 fixture 實測 424px，不能直接視為同一 viewport／fixture 的嚴格 A/B。保留兩列 44px + 底部 2px，90px 未達 84px 理想值。

## 工作包驗收
01–08 雙層 Header／Dropdown／spacing／padding／固定 controls／排版／transport／options Sheet：實作、Web fixture 通過。
09 Level 2 外框間距：實作，既有開啟／關閉／原位恢復回歸。
10 Level 3：共用 Header、transport 與外觀驗收；既有獨立教材內部重構未覆寫，整合尚待四張獨立 Golden 驗收。
11 沉浸閱讀：實作及 widget test，保留 transcript element、音訊位置及退出；未獨立執行 Web 截圖。
12 響應式：320／390／900／1280、大字體 1.3／2.0、明暗 Widget PASS，4 個 Web viewport；完整無障礙、實體 iPhone 未驗。
13 既有播放、精聽、字幕跟隨、教材：player_page 59 PASS（含八張更新 Golden）；全專案 551 PASS、5 既有 SKIP、4 FAIL（learning_notes_page 的 mobile_dark、desktop_light、grammar_mobile_light、sentence_desktop_dark 四張獨立 Golden）；不宣告整套 PASS。Flutter Analyze 0 issues。
14 三輪 Chromium 操作／截圖：PASS。語言選單、進階播放、即時學習、Tab、關閉位置不變均通過。實體裝置待驗。

## 重現
```sh
flutter build web --no-pub --target tool/web_minimal_workspace_qa.dart --output /tmp/elp-wp3264-browser
ELP_QA_OUTPUT=/tmp/elp-v23-qa PLAYWRIGHT_MODULE=/path/to/playwright node tool/web_minimal_workspace_qa.cjs
```
不發布 QA entrypoint。Chromium 138.0.7204.49；既有 flutter_tts Wasm dry-run 警告。第三輪編譯曾因磁碟不足失敗，僅清理本專案舊可再生編譯快取，重試成功。未改 AudioEngine、PlayerViewModel、Firebase、Drift、Schema、原始 SRT。未部署或 Commit。
[三輪截圖總覽](index.html) · [最終量測 JSON](round3/browser-measurements.json)

## 獨立發布驗收（release/wp-32.6.4）
原工作樹另有教材重構，故從 e1e2560 建立獨立 release worktree，只納入 WP-32.6.4，保留 V2.2 穩定教材內部實作；未包含並行教材重構。前三輪截圖為開發工作樹歷史證據（含當時教材 UI），不得視為此次發布的完整教材畫面。隔離版重新產生八張 player Golden、修正兩處測試 finder。實測全專案 553 PASS／5 既有 SKIP／0 FAIL；Analyze 0 issues；Chromium 4 viewport × 6 畫面、24 張 PNG、0 JS error。393×660 維持 Header 92、字幕 477、播放器 90 px。本分支獨立提交，未合併主工作樹、未 push。
