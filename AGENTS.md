# English Learning Player — AI Agent 作業規範

本儲存庫是以 Android、iOS、macOS、Web 為支援目標的 Flutter 雙語精聽播放器。Web 的實作與發布驗收由 WP-17 追蹤。所有 Agent 在修改程式前必須先讀本檔、`docs/README.md`、本次任務所對應的模組規格，以及 `docs/11-work-packages.md`。

## MVP Rapid Iteration（目前產品階段）

ELP 尚未正式上線，目前僅一位使用者。優先實際可用、清晰架構、快速迭代、保護資料及低 Firebase 成本。本策略僅適用 ELP，正式上架前再安排 Production Readiness。

- 詳細開發規格、精簡驗收、最低限度文件；重用現有程式及資料模型，避免過度抽象、假設性需求及重複框架。
- 新功能須接入實際 Runtime；除非僅要求研究或規劃，直接實作、驗證及修正，不必逐階段詢問。
- 新版驗證可用且資料安全轉移後，可淘汰未發布的舊版 API、同步協定、Feature Flag。不需要長期雙軌相容或完整歷史 Migration 矩陣。
- 保留教材、媒體、字幕、Learning Content、收藏、播放進度、資料夾、離線快取及重要待同步資料；資料契約變更須有必要遷移及備份。
- 依風險執行核心測試，優先 macOS 或 Web 實際驗證；平台專屬修改驗證該平台。不要求每次完整四平台回歸、大型 Benchmark 或大量 Mock。資料安全、同步一致性、授權與已知 Bug 仍須針對性測試。
- Firebase 優先 Local-first、快取、Snapshot、Delta Payload、Lazy Hydration、安全狀態合併；避免 N+1、全量掃描、高頻遠端輪詢。區分 HTTP、Firestore 計費讀寫、Storage 與 Functions 後端成本；不可僅轉移成本。一般效能驗證使用現有帳號規模。
- 文件優先更新既有 WP、README、測試與交棒紀錄，不新增多份重複報告。
- 未經授權不得正式部署 Firebase、執行破壞性資料操作、push 或配置付費資源；獲授權後可簡化部署並保留必要備份。
- 研究、架構分析與產生 Development Prompt 前，另讀 [PROMPT_GUIDELINES.md](docs/agent/PROMPT_GUIDELINES.md)，作為本檔的補充規範。 本檔是 ELP 開發政策的唯一正式來源；CodePilot Memory 僅作為來源索引，不得覆寫當前文件。

## 權威性順序
1. 使用者本次明確指示與安全限制。
2. 本檔與 `docs/00-product-requirements.md` 的已核准範圍。
3. `docs/01-architecture.md`、`docs/02-domain-models.md` 與各模組規格。
4. `docs/11-work-packages.md` 的任務驗收；Presentation 視覺規範以 `docs/15-editorial-design-system.md` 為準。
5. 對應的 `.agents/skills/*/SKILL.md` 與 Flutter/Dart 官方文件。

衝突時不要擅自改變產品行為；把衝突、選項、風險寫入 `docs/12-decisions-and-risks.md`。不可將「提議」視為使用者已批准的事實。

## 開發硬規則
- 先讀規格、檢查 `git status`，僅實作本次授權範圍；沿用既有 WP ID，簡單修改無須另拆工作包，不可覆蓋既有未提交變更。
- 遵守 Flutter 官方 View → ViewModel → Repository → Service 分層；複雜且可重用的規則才抽 Domain。共用 UI 與商業邏輯禁止直接使用 platform plugin。
- 專案決策採 Riverpod；官方架構 Skill 若示範 `ChangeNotifier` / `provider`，學習其責任分層，但在此專案使用 Riverpod DI / Notifier，不混用兩套狀態管理。
- 音訊必須經過 `AudioEngine` 單一入口；字幕對齊、循環、同步衝突、檔案配對應為可測試的純 Dart 邏輯。
- 必須同時考慮 Android、iOS、macOS、Web。原生存取使用 Platform Channel 或專用 Adapter，瀏覽器的資料庫、檔案存取與認證也透過平台 Adapter。Web 構建不可依賴原生專用 API。
- 使用者資料先落地、離線可用；網路同步可重試且具冪等性，不因資料夾來源刪除就直接抹除收藏及學習紀錄。
- 嚴禁將 Firebase admin 憑證、個人金鑰、簽章檔、登入 Token 或真實媒體教材提交 Git；客戶端 Firebase 設定不等於伺服器秘密，但仍依環境管理。
- 不要添加無關功能、帳號付費機制、強制 AI 或 Android 開發類比。
- 新增套件前檢查官方文件、現有 Flutter/Dart 相容性、macOS 支援與授權；不可默默升級 SDK 或繞過平台權限。
- Git Commit 訊息採 Conventional Commits：`<type>: <繁體中文摘要>`，必要時可加 scope；type 依實際變更選擇 fix、feat、refactor、docs、test、perf、chore 等。摘要用繁體中文明確說明變更，例如 `fix: 修正字幕跳轉與高亮不同步的問題`。Commit 前檢查 diff、驗證結果與暫存範圍；未經授權不得 push。
- 未實際執行的命令與真機測試不可標註 PASS。對需要 Apple Developer/Firebase 專案的步驟，標記 BLOCKED 與人工前置條件。

## Editorial Reader UI 硬規則（WP-22 / Visual Baseline v1.0）
- 所有 UI/UX 任務先讀 [設計規範](docs/15-editorial-design-system.md)、[Tokens](docs/design-system/editorial-tokens.json) 與 [WP-22 交棒](docs/agent/wp-22-editorial-handoff.md)。設計風格已獲使用者確認；重大視覺改動先提案確認，不得自行改品牌。
- 原生與 Web 共用 `lib/core/design_system/`；優先使用 `EditorialTheme`、`EditorialColors.of(context)`、`EditorialTypography`、`EditorialSpacing/Radius/Size` 與既有共用元件。Feature 不新增硬編碼品牌色、任意字體、獨立主題、裝飾漸層或重複元件。官方第三方品牌資產例外；必要的新 token 集中定義並同步 JSON 與測試。
- 暖白紙感、森林綠、襯線英文、低干擾控制；明暗主題皆必須可讀。保留裝置外觀及字幕偏好相容性；不得為了美觀移除功能、錯誤提示、唯讀限制或改動 AudioEngine、同步、資料契約。
- 以可用寬度及 TextScaler 決定排版；不關閉系統字體縮放。一般文字 4.5:1、必要控制邊界 3:1、操作區 48×48 logical px 為設計基準；使用可見焦點、Semantics、Tooltip，狀態不得只靠顏色。翻譯色使用 readableTranslation 保護對比。
- 依修改範圍驗證實際畫面；重要畫面考慮明暗、窄/寬視窗、大字體、功能回歸及適用 Golden；更新 Golden 前必須審查實際渲染，不得以更新基準掩蓋缺陷。區分使用者人工確認、工具觀察與未驗證平台，不把視覺驗收視為正式發布認證。
- 有相關變更時同步更新規格、Tokens 及測試；未完成驗收與既有缺陷記錄於 WP-22 及風險文件。

## Agent Skills
依任務選擇性讀取 `.agents/skills/`，詳見 `docs/13-skills-and-sources.md`。本專案附有 Flutter/Dart 官方維護的 Skill 副本與專案專屬 Skill `english-learning-player-engineering`。 開發、重構、Debug、Code Review 或架構研究時，先讀取 [ELP Engineering Skill](.agents/skills/english-learning-player-engineering/SKILL.md)；依其風險分級執行 GitNexus、Architecture Health 前後比較及棘輪原則，簡單修改不強制全量掃描。 架構敏感修改完成前必須執行 Skill 指定的 `tool/architecture_gate.py`，處理 FAIL／BLOCKED 並審查 Warning；不得以歷史基線冒充本次修改前快照。 Phase 7 的本機 Pre-commit Hook 已啟用；提交時以父版本及真正的 staged tree 重新稽核，CodePilot Gateway 路徑須完成新版部署後才啟用。不得跳過 Hook、偽造證據或自行變更 owner-private pins。

## 每個工作包的標準流程
1. 閱讀需求、既有規格及相關原始碼；複雜任務才需簡短計畫。
2. 實作並接入 Runtime，保留必要錯誤處理及資料契約。
3. 修改 Dart 時檢查相關檔案格式、執行 `flutter analyze` 與 `flutter test <相關測試路徑>`；依風險補 Repository、整合或 Firebase Emulator 測試。純文件修改不需 Flutter 測試。
4. 在適用平台實際操作核心流程；不預設完整四平台回歸。
5. 簡述修改、實測結果、未驗證項目及風險；更新必要既有文件。未執行的驗證不得標記 PASS。
6. 只在任務明確要求時 commit；不得自動 push、建立遠端資源或配置雲端計費。

## 已鎖定產品目標
M4A/MP3 音訊優先，雙語 SRT 自動/手動配對、逐句播放及精聽、跨 macOS/iOS/Android/Web 同帳號同步、Mac iCloud 授權資料夾綁定播放清單。Web 的選檔、瀏覽器儲存與 Google 登入見 [WP-17 規格](docs/14-web-platform.md)。iOS 直接資料夾監控與影片留待後續。

## 開發階段
Research → Implementation → Core Testing → Manual QA → Fix & Iterate。簡單任務可合併步驟，複雜或高風險任務才分階段，不強制指定模型。
