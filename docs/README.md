# 工程文件入口

> [市場化與四平台成長實作計畫](market-growth-plan.md) · [Newsroom 啟動與教材來源](../tool/newsroom/README.md) · [後續產品方向](newsroom-roadmap.md)

> 狀態：Specification baseline v0.1。Stage 1 契約及 Stage 2 WP-02..10、Stage 3 WP-11～WP-14 已重驗；遠端 playlist metadata 與實機跨裝置 E2E 仍有未完成項目，Gate C 尚未通過。日期：2026-11-17。
> 優先完成一條可量測的使用者旅程：Mac iCloud 資料夾新增 M4A＋雙 SRT → 自動配對匯入 → 雲端同步 → iPhone 同帳號續播。
> 2026-11-21 納入 Web 為第四個正式支援目標。Web 實作與發布驗收列入 WP-17。2026-11-24 新增同 UID password 唯讀登入工作包 WP-18；正式 Firebase 設定、Rules/Functions 部署仍待執行。

> 2026-11-27：Editorial Reader Visual Baseline v1.0 已獲使用者人工驗證回報；WP-22 主要 Flutter 視覺重構已實作，發布驗收與 Figma Phase 4 同步仍有未完成項目。

> 2026-11-27：新增產品功能盤點及競品研究；下一功能優先候選為每日智慧複習，完成後再研究與實作成熟競品的 AI 能力。此為產品研究及開發意向，尚非核准工作包。

> 2026-11-28：新增 WP-29 原生背景下載，Android WorkManager 與 iOS background URLSession 只處理已同意的雲端媒體下載；OS 實機生命週期驗收依交棒文件追蹤。

## 文件地圖與閱讀順序

| 文件 | 唯一責任 | 主要讀者 |
|---|---|---|
| [00-product-requirements.md](00-product-requirements.md) | MVP 目標、優先級、非目標、使用者旅程 | 全體 |
| [01-architecture.md](01-architecture.md) | 層級、依賴方向、模組邊界與 E2E 因果鏈 | Sol / Luna |
| [02-domain-models.md](02-domain-models.md) | 物件身分、狀態、SQLite/Firestore 契約 | Sol / Data Agent |
| [03-audio-player.md](03-audio-player.md) | AudioEngine 行為、Seek、Repeat、平台中斷 | Player Agent |
| [04-subtitle-engine.md](04-subtitle-engine.md) | SRT 解析、配對、對齊、校正 | Subtitle Agent |
| [05-learning-and-ui.md](05-learning-and-ui.md) | 精聽狀態機、UI、無障礙與 RWD | UI Agent |
| [06-cloud-sync.md](06-cloud-sync.md) | Firebase 傳輸、離線、衝突、資料安全 | Sync Agent |
| [07-icloud-folder-sync.md](07-icloud-folder-sync.md) | macOS/iOS 授權資料夾、掃描與限制 | Native Agent |
| [08-testing-and-quality.md](08-testing-and-quality.md) | 測試矩陣、命令、真機驗收與 release gate | QA Agent |
| [09-four-stage-execution.md](09-four-stage-execution.md) | 四階段模型分工、退出條件與交棒 | Orchestrator |
| [10-agent-prompts.md](10-agent-prompts.md) | 可直接貼給不同強度模型的 Prompt | 使用者 |
| [11-work-packages.md](11-work-packages.md) | 可單獨執行的工作包 ID、相依與驗收 | Executor |
| [12-decisions-and-risks.md](12-decisions-and-risks.md) | ADR、未決事項、風險與決策人 | Sol |
| [13-skills-and-sources.md](13-skills-and-sources.md) | 官方 Skill 安裝、更新、來源與覆寫 | 全體 |
| [14-web-platform.md](14-web-platform.md) | Web 平台範圍、瀏覽器儲存、Google Web OAuth、WP-17 驗收 | Web Agent / QA |
| [15-editorial-design-system.md](15-editorial-design-system.md) | Editorial Reader 明暗主題、共用元件與無障礙規格（Visual Baseline v1.0） | UI Agent / QA |
| [16-product-research-and-roadmap.md](16-product-research-and-roadmap.md) | 現有功能盤點、競品研究、每日智慧複習與後續 AI 候選 Roadmap（研究提案） | PM / Product Agent / Architecture |
| [market-growth-plan.md](market-growth-plan.md) | 市場化與四平台成長實作計畫（Phase 1–4 定案、檔案契約、驗證命令與 Agent 交接入口） | 全體 / Product / Executor |

## 讀法：接收 → 處理 → 輸出
每一個元件都要回答：收到上一層什麼？處理哪些規則？交給下一層什麼？如何證明正確？不得堆砌互不相連的檔案名稱。

## 開發守則
- `AGENTS.md` 是 Codex 專案進入點；技能採 `.agents/skills/<name>/SKILL.md`。
- 指定工作包如 `WP-02`，先閱讀任務所引文件，不必每次讀完整文件庫。
- [WP-00／WP-01 交棒](agent/wp-00-01-handoff.md) 記錄現有程式契約、平台證據與後續工作包的驗證範圍。
- [WP-12 交棒](agent/wp-12-handoff.md) 記錄資料夾掃描重整、本機清單、schema v6 與遠端 metadata 限制。
- [WP-13 交棒](agent/wp-13-handoff.md) 記錄多裝置離線衝突、帳號切換安全與真實雲端驗證限制。
- [WP-14 與 Gate C 交棒](agent/wp-14-handoff.md) 記錄 Stage 3 的真機證據與未完成項目。
- [WP-14 Firebase 同步交棒](agent/wp-14-firebase-handoff.md) 記錄 App 同步接線、本機 Emulator 驗收及遠端部署前置條件。
- [WP-15 Stage 4 QA 報告](agent/wp-15-qa-report.md) 記錄 FR 回歸矩陣、失敗注入、Gate D 結果與未解阻礙。
- [WP-16 架構修正](agent/wp-16-architecture-remediation.md) 記錄元件拆分、行為修正、回歸證據與發布條件。
- [WP-17 Web 實作交棒](agent/wp-17-implementation-handoff.md) 記錄分段操作、鎖版資產、測試與交回架構審查的條件。第一段可用 [Prompt E](10-agent-prompts.md#prompt-e--wp-17-第一段-web-實作) 開始。
- [WP-18 唯讀登入交棒](agent/wp-18-readonly-account-handoff.md) 記錄 username alias、同 UID credential linking、服務端寫入拒絕及正式啟用前置條件。
- [WP-19 Dictionary 交棒](agent/wp-19-dictionary-handoff.md) 記錄字幕單字查詢、BlackCatNews API/模型契約、Drift local-first cache 與驗收限制。
- [WP-20 單字庫原句卡規格](agent/wp-20-word-bank-original-context-spec.md) 定義字幕快照、片段回放、TTS 備援與同步契約。
- [WP-20 實作交接](agent/wp-20-handoff.md) 記錄完成項目、測試結果與平台驗收限制。
- [WP-06.1 字幕自動跟隨交棒](agent/wp-06.1-transcript-follow-handoff.md) 記錄長距離精確定位、即時高亮及逐 Frame 回歸驗收。
- [WP-22 Editorial Reader 交棒](agent/wp-22-editorial-handoff.md) 記錄已實作模組、使用者人工驗收、自動化證據、既有缺陷與發布前剩餘項目。
- [Editorial Tokens](design-system/editorial-tokens.json) 為設計系統機器可讀對照基線；Flutter 色彩契約測試須與其一致。
- [WP-23 交棒](agent/wp-23-handoff.md) 記錄播放紀錄、教材卡字幕軌摘要及字幕分類行為與驗收。
- [WP-24 單字庫多段原句與回填](agent/wp-24-multi-context-handoff.md) 記錄逐帳號字幕掃描、本機回填、append-only 雲端同步與唯讀規則。
- [WP-28 本機資料權威與 Repository 收斂](agent/wp-28-local-data-ssot.md) 記錄資料來源、同步投影、持久化邊界與驗收。
- [WP-29 原生背景下載](agent/wp-29-background-download-handoff.md) 記錄 Android/iOS 原生下載 Adapter、權限與同意邊界、測試和實機驗收狀態。

- [WP-32 AI Learning Content Engine 規格](agent/wp-32-learning-content-spec.md)：字幕教材、sidecar、版本、離線、同步、UI、生成與驗收；規劃草案。
- [WP-32.1 實作交棒](agent/wp-32.1-learning-content-handoff.md)：實際 v1 契約、24 項新增測試及全專案回歸結果。
- [WP-32.2 持久化交棒](agent/wp-32.2-learning-persistence-handoff.md)：schema v19、Repository、版本與索引、16 項新增測試及回歸。
- [WP-32.3 匯入與同步交棒](agent/wp-32.3-learning-import-sync-handoff.md)：schema v20、手動／資料夾匯入、durable outbox、Firebase Rules／Emulator、待驗證教材與版本選擇。
- [WP-32.3.1 Mutable Cloud Sync 交棒](agent/wp-32.3.1-mutable-learning-sync-handoff.md)：固定 current、Owner 覆寫／刪除、SQLite v24、Emulator 與正式 Rules 唯讀驗證。
- [WP-32.4 單字與片語 UI 交棒](agent/wp-32.4-learning-notes-ui-handoff.md)：Learning Notes、字典整合、44 項新增測試與 Golden。
- [WP-32.5 文法與長難句 UI 交棒](agent/wp-32.5-grammar-sentence-ui-handoff.md)：四分類、手動 CEFR 篩選、原句與分析、7 項新增測試與 Golden。
- [WP-32.6 字幕高亮與原音整合交棒](agent/wp-32.6-playback-integration-handoff.md)：validated index、clip lifecycle、17 項新增測試。

- [WP-32.7 CodePilot 批次生成交棒](agent/wp-32.7-codepilot-batch-handoff.md)：CLI、13 項測試、合成三案例。
- [批次生成操作指南](learning-content/batch-generation-guide.md)：prepare/assemble/publish、審查與安全。

- [WP-32.7.1 真實教材整合驗收](agent/wp-32.7.1-real-content-integration-handoff.md)：10 份修訂教材、110 notes/130 contexts、macOS 原生隔離驗收與剩餘 Gate。

- [WP-32.8 CEFR 與個人化學習交棒](agent/wp-32.8-personalized-learning-handoff.md)：schema v21、本機個人化、13 新測試、macOS 隔離操作。

- [WP-32.8.1 ChatGPT 教材生成套件](agent/wp-32.8.1-chatgpt-learning-kit-handoff.md)：可攜 ZIP、31 組 VM/JS parity、真正 importer 驗收、使用方式。

- [WP-32.6.1 Player UI/UX V2 P0 交棒](agent/wp-32.6.1-player-workspace-p0-handoff.md)：三 Tab、四類本句教材、原句定位、全寬字幕、527 PASS／5 SKIP、7 張 Golden 與 Web JS Build。

- [WP-32.6.2 V2.1 真實瀏覽器截圖驗收](agent/v2.1-visual-qa/README.md)。

- [WP-32.6.3 V2.2 Contextual Learning Bottom Sheet 交棒](agent/wp-32.6.3-visual-qa/README.md)：播放與跟隨隔離、四類即時教材、實際瀏覽器操作及截圖。

- [WP-32.6.4 V2.3 Minimal Reading Workspace](agent/wp-32.6.4-workspace-qa/README.md)：三輪截圖、設計審查、量測與回歸結果。

- [三層式教材 UI 三輪截圖及整合發布驗收](agent/wp-32.6.4-visual-qa/README.md)

- [WP-32.6.5 Player V2.4 Instant Open & Progressive Loading](agent/wp-32.6.5-progressive-qa/README.md)：分區載入、兩輪截圖、全量回歸與正式發布驗收。
- [WP-32.6.6 Playback Diagnostics](agent/wp-32.6.6-playback-diagnostics.md)：Debug 原音追蹤、按台灣時間及教材/單字查詢、Release 排除。

- [WP-32.6.7 Playback Reliability & Resource Lifecycle Hardening](agent/wp-32.6.7-playback-reliability-hardening.md)：實作、測試、Debug 操作及未驗收限制。

- [WP-32.6.8 Playback Startup Performance Optimization](agent/wp-32.6.8-startup-performance/README.md)：連線池、效能基準、M4A 稽核及實機驗收限制。

- [WP-32.6.9 Predictive Playback & Startup Acceleration](agent/wp-32.6.9-predictive-playback/README.md)：清單預取、權限／預算／取消保護、Benchmark、Fast Start 檢查及實機 Gate。

- [WP-32.6.10 Advanced Streaming & Buffer Optimization](agent/wp-32.6.10-advanced-streaming/README.md)：精確續播索引、Chunk／續播 Benchmark、預取觀測與待驗項目。

- [WP-33 Incremental Cloud Sync](agent/wp-33-incremental-cloud-sync/README.md)：全量/增量同步 Runtime、快照、進度同步與驗收交棒；進行中。

- [WP-35 自適應導覽互動原型](agent/wp-35-adaptive-app-shell/README.md)：Phase 1 渲染證據、互動驗收與正式接入契約。

- [WP-36 Offline-first Playback](agent/wp-36-offline-first-playback.md)：離線播放 P0 修復、後續零額外雲端讀取策略與驗收。
