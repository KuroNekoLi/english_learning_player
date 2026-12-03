# 三層式教材 UI — 整合發布驗收
2026-12-03，沿用 Learning Document V1，與 WP-32.6.4 Minimal Reading Workspace 整合。

- Lv1：預設收合的快速列表；音標僅有資料時顯示；保留發音與學習狀態。
- Lv2：單字、片語呈現一個字幕原句及一個既有延伸例句，文法增加句型結構，長難句增加主幹及拆解摘要。缺漏內容不補造，原文高亮使用已驗證 UTF-16 範圍，例句僅在唯一明確匹配時高亮。
- Lv3：獨立閱讀畫面，保留原列表位置與展開狀態；重用既有教材解析、原音定位與個人學習操作。
- Round 1 資訊架構；Round 2 密度及控制列；Round 3 最終視覺精修。每輪 15 張 Chromium PNG，合計 45 張。release 為既有最終 QA build 重跑的 15 張發布驗收截圖，不是第四輪設計。
- 三種 viewport：393×661 淺色、390×650 深色、320×600 淺色。Chromium 138.0.7204.49。合成 V1 教材與 FakeAudioEngine；三種尺寸均通過，JS 錯誤 0；Lv1→Lv2→Lv3→返回保持 62000ms 及播放狀態。
- 最終整合版播放器 90 logical px。完整功能回歸 556 PASS、5 既有 SKIP、0 FAIL；教材與播放器專項含 Golden 113 PASS；更新並目視確認五張待確認 Golden；Flutter Analyze 0 issues。
- 未改 JSON Schema、Drift、Firebase 資料契約或原始 SRT。實體 iPhone、正式登入與真實音訊人工驗收仍待完成。僅部署正式 JS Web 入口，不發布 QA fixture。

## 重現
```sh
flutter build web --no-pub --target tool/web_player_visual_qa.dart --output /tmp/elp-learning-v2-browser
PLAYWRIGHT_MODULE=/path/to/playwright ELP_QA_OUTPUT=/tmp/elp-learning-release-qa node tool/web_learning_layers_qa.cjs
```

各資料夾附原始 browser-measurements.json 與 15 張 PNG。播放器改版另見 [workspace QA](../wp-32.6.4-workspace-qa/README.md)。
