# 可拆派 Work Packages（WP）與驗收契約

**單位原則**：每 WP 含「接收 → 處理 → 輸出 → 驗證」，代碼與測試一起提交。依賴完成才開始下一 WP。目前的交付與驗收以各工作包交棒及 Gate 紀錄為準。

| ID | 階段/模型 | 依賴 | 輸入 → 處理 → 輸出 | 最低驗收 |
|---|---|---|---|---|
| WP-00 | S1 Sol High | 初始 repo | Flutter 專案 → SDK/套件/Android+iOS+Mac 相容性盤查 → versions/阻礙清單 | 真實 analyze/test/build 報告與可重現命令 |
| WP-01 | S1 Sol High | 00 | docs → 凍結 interface、schema、ADR、mock → 可測骨架 | AudioEngine/Repo/FolderGateway 假實作可被測試；未決明列 |
| WP-02 | S2 Luna High | 01 | 手動選檔 → copy/app support、hash、SQLite record → LocalReady Material | 重啟可載入；匯入重覆檔不重覆；跨帳號本機資料隔離 |
| WP-03 | S2 Luna High | 01,02 | SRT bytes + 音檔名稱 → parser/matcher/aligner → tracks/cues | T-SRT-01..09，手動優先與一對多驗證 |
| WP-04 | S2 Luna High | 01,02 | 播放命令 → AudioEngine/just_audio → snapshots | T-AUDIO-01..08，loop 取消、切換競態與倍速 |
| WP-05 | S2 Luna High | 03,04 | 播放與 cue → LearningSession reveal/loop → learning state | T-LEARN-01..05，next cue 重置字幕遮蔽 |
| WP-06 | S2 Luna High | 02-05 | models/state → Mobile/Mac responsive UI → Library/Player/Sheet | 320dp & 1280px、文字縮放、Widget tests |
| WP-06.1 | 字幕自動跟隨修正（2026-12-02） | WP-06、WP-22、WP-32.6 | 目前 cue ID → 索引錨定的 lazy slivers / 近距離平滑捲動 → 首次可見即高亮 | T-TRANSCRIPT-01：100/500/1000 不等高字幕、手動跟隨、快速 seek、播放高亮與列高、明暗 Golden；實機待驗。見 [交棒](agent/wp-06.1-transcript-follow-handoff.md)。 |
| WP-06.2 | Subtitle Follow & Scroll UX V2（2026-12-04） | WP-06.1、WP-22、WP-32.6.4 | Follow policy / intent / suspensions → Safe Reading Zone + adaptive motion → persisted manual/delayed/disabled preference | Controller unit、transcript/player widget + Golden、format/analyze/full test/Web release; synthetic benchmark recorded; Chromium evidence and device acceptance limits documented. 見 [交棒與研究報告](agent/wp-06.2-follow-scroll-ux-v2/README.md)。 |
| WP-07 | S2 Luna High | 03,06 | user bookmark action → SQLite anchor → Favorites playback | 重啟與字幕更新不遺失，能重定位 |
| WP-08 | S2 Luna High | 01,02 | LocalReady + Auth → Storage/Firestore outbox → CloudReady | Emulator 正反權限、斷線/重試/去重 |
| WP-09 | S2 Luna High | 04,08 | progress events → local checkpoint/outbox/merge → canonical progress | T-SYNC-01..10；不可遠端強制 seek |
| WP-10 | S2 Luna High | 04 | 音訊事件 → platform media session → background controls | Android/iOS smoke + Mac 限制清單 |
| WP-11 | S3 Sol High | 01,02,08 | Mac 用戶 folder 授權 → bookmark/scan events → Gateway result | 權限恢復/撤銷、部分下載、sandbox package |
| WP-12 | S3 Sol High | 03,08,11 | folder scan → reconcile folder hierarchy + playlist + import/outbox → remote metadata | 本機掃描重整、來源資料夾/子資料夾映射、教材分類歸屬、單檔進度卡、清單與素材 outbox；正式跨裝置驗收待發布。來源綁定依裝置管理；晚到/未標記雙語 SRT、WebM 匯入、rename、刪來源不刪收藏已自動測試。媒體雲端上限 200 MiB；正式 Rules 尚待部署。 |
| WP-13 | S3 Sol High | 08,09 | 多裝置離線操作 → conflict/auth/queued writes → safe merge | 本機 fake ledger 交錯寫、consent 後/claim 後切帳號、提交後切帳號同 opId 回放、權限拒絕均已測；Firebase/實機跨裝置 BLOCKED |
| WP-14 | S3 Sol High | 06,10-13 | Mac iCloud folder → Firebase → iPhone / Android → 播放續播 | iOS／Android Debug 與 Release 使用不同 App ID，可並存安裝；實機 E2E 證據。Mac 原生匯入、Emulator 下載和本機雙 profile 接收已驗；iPhone／Android 完整鏈路 BLOCKED，見 [WP-14 交棒](agent/wp-14-handoff.md) |
| WP-15 | S4 Luna High | 02-14 | FR/fixtures → 回歸與失敗注入 → QA 報告 | docs/08 Gate D 的測試面向；各 FR 有結果 |
| WP-16 | S4 Sol High | 15 | code/data flow → 架構/安全審查 → findings + release decision | P0/P1 無隱藏 blocker，風險與決策可追 |
| WP-17 | 平台擴充 | 02–09、14 登入契約 | 瀏覽器選檔 → Drift WasmDatabase＋私有媒體儲存 → Google Web OAuth → Web 本機學習及同帳號同步 | T-WEB-01..06；Web build、離線升級、分頁與 UID 隔離、真實 Google OAuth、跨裝置續播及原生回歸。見 [Web 平台規格](14-web-platform.md)。 |
| WP-18 | Auth／同步安全 | WP-14、WP-17 | Google owner UID → Callable 建立獨立 Email/Password reader UID 並設定 owner claim → reader 唯讀下載 profile | 原生/Web 登入、Firestore/Storage deny-write Emulator 測試、Callable deny-write、reader 本機資料隔離；Console provider、allowlist UID、Rules/Functions 正式部署與真實登入另列 BLOCKED。見 [WP-18 交棒](agent/wp-18-readonly-account-handoff.md)。 |
| WP-19 | Dictionary 增量功能 | WP-03、WP-06、WP-08 | 滑鼠停留或長按英文字幕單字、SQLite SSOT 查詢快取、字典浮窗、單字與例句朗讀、跨裝置同步的帳號單字庫 | 快取命中不呼叫 API（不設 TTL）、缺失/損壞才回源、SQLite 重建 Repository 後命中、同詞併發只查一次；另含 DTO、滑鼠/觸控、語音及 Firebase Emulator 同帳號與唯讀驗收。支援 Android/iOS/macOS/Web。詳見 ADR-040 與 [WP-19 交棒](agent/wp-19-dictionary-handoff.md)。 |
| WP-20 | 單字庫原句卡 | WP-03、WP-04、WP-08、WP-19 | 從字幕收藏時擷取雙語字幕與偏移後音訊區間 → 以既有單字庫 payload 同步 → 詳情卡播放原音或 TTS 備援 | SQLite 舊資料相容、首次原句去重、補加不改收藏排序、字幕偏移單次套用、片段精確起訖、播放器進度暫停與恢復、缺檔 TTS、唯讀與帳號同步。支援 Android/iOS/macOS/Web。見 [WP-20 規格](agent/wp-20-word-bank-original-context-spec.md)。 |
| WP-21 | 續播與進度同步 | WP-06、WP-09、WP-17 | 本機播放 checkpoint → 首頁迷你播放器 → 已同意帳號的 progress outbox 自動同步 → 版本衝突候選 | 本機重開恢復、四平台首頁入口、播放中進度持續更新、progress-only queue 背景派送、UID 隔離、舊 DB migration、衝突不自動 seek；真實兩裝置 Firebase 驗收另列。見 ADR-036。 |
| WP-22 | Editorial 產品視覺重構 | WP-06、WP-19、WP-20、WP-21 | Phase 4 tokens → 全平台共用 Theme/元件 → Player/Dictionary/Library/WordBank/Bookmarks/Account 外觀 → 回歸與上架 QA | 保留既有功能及持久化；明暗與字體、對比、RWD、Widget/Golden、實機驗收；外部阻礙另列。見 [設計系統](15-editorial-design-system.md) 與 [WP-22 交棒](agent/wp-22-editorial-handoff.md)。Visual Baseline v1.0 已人工確認；release gate 未關閉。 |
| WP-23 | 教材庫歷史與字幕可見性 | WP-03、WP-21、WP-22 | 本機最近播放位置及教材字幕軌摘要 → 教材庫直接顯示字幕/狀態、字幕分類、可播放歷史頁 → 四平台共用 UI | 歷史按最近播放排序且可直接續播，可單筆或多選刪除而保留進度；教材卡可見字幕軌及同步狀態；可切換「全部/依字幕分類」；不破壞資料夾、下載與文字縮放。見 [WP-23 交棒](agent/wp-23-handoff.md)。 |
| WP-24 | 單字庫多段原句與雲端回填 | WP-03、WP-17、WP-18、WP-19、WP-20 | 同帳號字幕軌全量 token 掃描 → 每個收藏詞保存多段雙語原句 → UID 隔離的 Firestore append-only contexts 同步／既有單句回填 | 支援字幕先於/後於收藏匯入、offset/時間對齊、重複掃描冪等、重開 DB、帳號範圍及 Firebase Rules；舊單句格式相容；唯讀 reader 僅下載，不能回寫；不使用字幕全文雲端搜尋或背景檔案監聽。詳見 [WP-24 規格](agent/wp-24-multi-context-handoff.md)。 |
| WP-28 | 本機資料權威與 Repository 收斂 | WP-12、WP-19、WP-21、WP-23、WP-24 | 帳號範圍的 SQLite 讀寫 → 共用 Repository 和投影 → 教材清單、單字庫、續播紀錄與同步 | 快取命中零 API、DB 重開與帳號隔離、收藏切帳號與唯讀限制、改名及墓碑投影一致、最近播放排序一致。見 [WP-28 交棒](agent/wp-28-local-data-ssot.md)。 |
| WP-29 | Android/iOS 原生背景下載 | WP-08、WP-14、WP-17、WP-28 | 已同意同步的 owner-scoped 雲端媒體 → Android WorkManager／iOS background URLSession → 私有暫存、SHA-256 驗證、MediaStore/Repository 發布 | App system suspend/termination 可續傳或下次啟動重接；同意撤回/登出取消；hash/大小/MIME/UID 不符不得發布；format/analyze/test、Android/iOS builds 與兩台實機的系統背景生命週期驗收分開記錄。force-stop/force-quit 明確列為不保證。見 [WP-29 交棒](agent/wp-29-background-download-handoff.md)。 |
| WP-30 | 教材目錄與按需媒體 | WP-08、WP-14、WP-17、WP-28、WP-29 | 完整雲端目錄／SRT／進度落地 → 點擊播放時選擇本機副本或授權串流 → 明確下載時驗證並保存完整檔 | 四平台共用流程、舊資料升級、同帳號／唯讀隔離、串流拒權與到期、離線下載及同 ID 版本替換。 |
| WP-31 | 持久化串流快取（Native 實作完成，發布待驗收） | WP-04、WP-18、WP-28、WP-29、WP-30 | 帳號與版本授權 → 共用 Media Cache Manager → Native Range Cache → Loopback Gateway 與預載控制 | Native 原型與 Apple 階段驗收完成；真機鎖屏、Android 最新版、弱網與正式 Firebase 驗收仍待完成，旗標預設關閉。WP-31.5 完整儲存 UI、WP-31.6 Web Cache Backend 延後；見 [WP-31 設計](agent/wp-31-media-cache-manager-design.md)。 |
| WP-32.0 | 規劃 | main | 原始碼基準 → 規格、依賴、風險 | 本規格與 backlog；僅文件驗收 |
| WP-32.1 | Schema/字幕對齊 | 32.0,03 | portable schema、重組、anchor validator、fixture | T-LC-01/02；純 Dart |
| WP-32.2 | Local repository | 32.1,28 | Drift migration、交易、Riverpod、查詢索引 | T-LC-03；帳號隔離 |
| WP-32.3 | 匯入與同步 | 32.2,08,18 | 手動/資料夾 sidecar、outbox、Rules | T-LC-04；離線與 reader |
| WP-32.3.1 | Mutable Cloud Sync | 32.3,18 | current 固定路徑、Owner 覆寫/刪除、SQLite v24、字幕先於教材 | T-LC-04 Emulator PASS；四平台正式實機待驗；[交棒](agent/wp-32.3.1-mutable-learning-sync-handoff.md) |
| WP-32.4 | 單字與片語 UI | 32.2,19,20,22 | 學習面板、語境、字典/收藏 | T-LC-06；不覆寫字典 |
| WP-32.5 | 文法與長難句 UI | 32.4 | 結構拆解與原句 | T-LC-06；分級篩選 |
| WP-32.6 | 字幕及播放整合 | 32.3,32.5,04,05,20 | span 高亮、clip、精聽 | T-LC-05；WP-31 合併回歸 |
| WP-32.6.1 | Player UI/UX V2 P0 整合學習工作區 | 06.1,22,32.4,32.5,32.6 | 同一播放器三 Tab、四類教材就近入口、原句定位、全寬字幕與漸進揭露 | T-LC-05/06、T-TRANSCRIPT-01、P0 Widget/Golden、Web JS Build；[交棒](agent/wp-32.6.1-player-workspace-p0-handoff.md) |
| WP-32.6.2 | Player UI/UX V2.1 Mobile Density | 32.6.1,22 | 精簡預設、字幕卡重整、語言控制、漸進揭露 | 541 PASS、Web 瀏覽器 fixture、手機實機待驗；[交棒](agent/v2.1-visual-qa/README.md) |
| WP-32.6.3 | Contextual Learning Bottom Sheet（V2.2） | 32.6.1,32.6.2,06.1 | 四類本句清單／精準標註、獨立 Sheet、暫停恢復權限、Level 3 銜接 | T-LC-05/06、T-TRANSCRIPT-01、12 專項、552 PASS／5 SKIP、Chromium fixture；[交棒](agent/wp-32.6.3-visual-qa/README.md) |
| WP-32.6.4 | Player UI V2.3 Minimal Reading Workspace | 32.6.2,32.6.3,22 | 雙層 Header、統一 spacing、固定字幕控制欄、播放設定 Sheet、沉浸閱讀 | Chromium 三輪、393×660 字幕區 72.3%；整合版全套 556 PASS／5 SKIP／0 FAIL；[交棒](agent/wp-32.6.4-workspace-qa/README.md) |
| WP-32.6.5 | Player V2.4 Instant Open & Progressive Loading | 32.6.4 | 本機字幕優先、資源解耦、分區載入與重試、同步去重及帳號切換保護 | 71 個測試檔、564 PASS／5 SKIP／0 FAIL；兩輪 UI 審查及正式建置通過；[驗收](agent/wp-32.6.5-progressive-qa/README.md) |
| WP-32.6.6 | Playback Diagnostics（Debug only） | 32.6,31 | 原音 Trace ID、時間/文章/單字、Seek/狀態/停止、Range/cache、持久化本地診斷 | 5 專項、561 PASS/5 SKIP、Release JS marker 不存在；[交棒](agent/wp-32.6.6-playback-diagnostics.md) |
| WP-32.6.7 | Playback Reliability & Resource Lifecycle Hardening | 32.6.5,32.6.6 | 同步去重、帳號級 DB、有限遠端進度等待、Startup Trace、來源逾時與附加資源解耦 | 593 PASS／5 SKIP、Release JS PASS；原生解碼取消及實機驗收待完成；[交棒](agent/wp-32.6.7-playback-reliability-hardening.md) |
| WP-32.6.8 | Playback Startup Performance Optimization | 32.6.7,31 | Native Range HTTP 連線重用、傳輸效能 Benchmark、Fast Start 稽核、Startup 統計 | 597 PASS／5 SKIP；本機傳輸基準通過，實機 TTFA／Firebase 待驗；[交棒](agent/wp-32.6.8-startup-performance/README.md) |
| WP-32.6.9 | Predictive Playback & Startup Acceleration | 32.6.7,32.6.8,31 | 清單候選預取、Cache 預初始化、流量與取消隔離、Web preconnect、效能基準及 Fast Start 稽核 | 606 PASS／5 SKIP、Release JS PASS；原生旗標保持預設關閉、實機 TTFA 與 Buffer 待驗；[交棒](agent/wp-32.6.9-predictive-playback/README.md) |
| WP-32.6.10 | Advanced Streaming & Buffer Optimization | 32.6.9,31 | M4A 精確續播區塊預取、Chunk 效能對照、預取觀測 | 612 PASS／5 SKIP；原生旗標維持關閉；Descriptor／下一篇預取與實機驗收待完成；[交棒](agent/wp-32.6.10-advanced-streaming/README.md) |
| WP-32.7 | 外部批次生成 | 32.1,32.3 | CodePilot/CLI、manifest、驗證 | T-LC-07；私有素材不得 commit |
| WP-32.8 | 個人化 | 32.6,32.7 | CEFR 排序、個人狀態、收藏遷移、schema v23（整合後） | T-LC-09 PASS、本機與 macOS 隔離驗收；learner state 跨裝置同步未實作 |
| WP-32.8.1 | ChatGPT Learning Content Generation Kit | 32.7,32.8 | 可攜 JS/Python、Schema、Skill、Prompt、核准輸出 | T-LC-10 PASS；新對話實際素材試行待驗 |
| WP-33 | Incremental Cloud Sync & Data Consistency Optimization | WP-08、WP-13、WP-28、WP-30、WP-32.3.1 | Full catalog baseline → 多方案比較/ADR → scoped cursor、delta/tombstone、priority hydration、adaptive scheduling、diagnostics → Emulator/Fake/SQLite benchmarks | WP-33.0–33.9 核心流程及正式後端部署已完成；實際成本與客戶端驗收待驗。新增 WP-33.10 成本最佳化。見 [WP-33 交棒](agent/wp-33-incremental-cloud-sync/README.md)。 |
| WP-33.10 | Firestore Cost Optimization | WP-33.3、WP-33.5、WP-33.9 | 增量單字庫 targeted hydration → 初始化與單字庫 baseline 解耦 → 安全讀取診斷 | 不再每次 catalog poll 全量列舉 wordBank/wordContexts；測試增量事件與缺少單字庫 cursor；Emulator/Runtime 回歸。正式每日讀取量與客戶端版本歸因仍待人工監控，無部署或回填。見 [WP-33.10](agent/wp-33-incremental-cloud-sync/WP-33.10.md)。 |
| WP-33.11 | Read Amplification Audit | WP-33.10 | iPhone 真機逐類別 HTTP baseline → 查明 404/失敗與 hydration 路徑 → 細化安全診斷 | 原始 run IDs、status、duration、document/byte count；optional document 404 不當成錯誤；不得將 request 數當 billable reads；initial-full 失敗與新版真機對照須保留證據缺口。見 [WP-33.11](agent/wp-33-incremental-cloud-sync/WP-33.11.md)。 |
| WP-33.12 | Account Snapshot Schema & Size Benchmark | WP-33.11 | Catalog Snapshot schema、Firestore size budget、manifest-only synthetic benchmark、原始檔名相容性 | schema validator 與合成尺寸 benchmark 已完成；snapshot transport/projector、Storage pointer fallback、SQLite atomic importer 及 Emulator 驗證待續。見 [WP-33.12](agent/wp-33-incremental-cloud-sync/WP-33.12.md)。 |
| WP-33.13 | Snapshot Projector, Journal V2 & Backfill | WP-33.12 | transaction projector、直接 payload journal V2、可恢復 backfill、source-order safety | Projector/reducer 有 unit test，trigger 預設 disabled；安全一致性 backfill、large snapshot publication 與 Emulator trigger acceptance 尚未完成。見 [WP-33.13](agent/wp-33-incremental-cloud-sync/WP-33.13.md)。 |
| WP-33.14 | Flutter Snapshot Bootstrap | WP-33.13 | 一次 snapshot GET → SQLite metadata atomic apply → 同 transaction cursor/high-water 初始化 | Flutter Runtime/DI 與 SQLite atomic importer 已接線；未 Ready Emulator fail-closed 路徑通過，Ready projector bootstrap、large-account 與正式 readiness 尚未驗收。見 [WP-33.14](agent/wp-33-incremental-cloud-sync/WP-33.14.md)。 |
| WP-33.15 | Delta Payload, Sync State & Lazy Hydration | WP-33.13, WP-33.14 | one-GET Sync State gate、獨立 sparse progress、targeted catalog delta、on-demand content | Runtime gate/direct payload/sparse progress/lazy body path 已接線；10 輪 idle HTTP fake 通過。Server projector flags 關閉，完整 Ready Emulator 路徑與事件故障場景尚未驗收。見 [WP-33.15](agent/wp-33-incremental-cloud-sync/WP-33.15.md)。 |
| WP-33.16 | Cross-platform Verification | WP-33.11–WP-33.15 | 新版真機前後逐類別 report、四平台建置/行為、cost proxy 與播放回歸 | 四平台建置、本機 suite、Emulator 未 Ready fail-closed 測試完成；291/1,000/5,000 Ready Runtime Emulator、Storage/playback trace 及 iPhone 新版 Log 未完成，整體驗收仍開放。見 [WP-33.16](agent/wp-33-incremental-cloud-sync/WP-33.16.md)。 |
| WP-33.17 | Playback Progress Synchronization Optimization | WP-33.15、WP-33.16 | Playback snapshots → 15s SQLite checkpoint → coalesced Outbox → 120s/priority progress-only upload | local no-op 去重、未送操作 coalescing、in-flight hash 穩定、Preview 隔離、同內容後端 no-op、progress diagnostics；Flutter 核心與 Firebase Emulator/macOS 驗證記於 [WP-33.17](agent/wp-33-incremental-cloud-sync/WP-33.17.md)。 |
| WP-32.9 | AI Backend（暫緩、待批准） | 32.7 | job queue、quota、consent、API secrets | T-LC-08；不自動部署 |
| WP-32.10 | 品質 Benchmark | 32.6,32.7 | 跨平台回歸、內容人工審查 | T-LC-01～07；未驗項明列 |
| WP-32.11 | 複習（P2） | 32.8,32.10 | 間隔複習、卡片 | 狀態遷移與離線 |
| WP-32.12 | 測驗（P2） | 32.11 | 語境、聽力、文法測驗 | 答案可追溯、評分驗證 |
| WP-32.13 | 跨教材知識（P3） | 32.8,32.10 | 詞義/文法多原句索引 | 不同詞義區分、原音定位 |

## 工作包共通 Definition of Done
1. 產出既有模組介面可使用，不引入未核准的隱藏相依。
2. 至少一個成功、一個失敗、一個邊界案例可自動化測試。
3. 執行 `dart format`, `flutter analyze`, `flutter test`，並照實回報受影響的原生裝置與 Web 瀏覽器結果。WP-17 維護 Web 發布證據。
4. 影響資料模型與雲端規則需對應 migration / Emulator test。
5. 不編造資源、不引入真實教材或機密、不自行推送遠端。
6. 把未完成、阻礙與規格變更提議記到 ADR 或交棒摘要。

## 最佳切分與並行
- WP-03 Subtitle 和 WP-04 Audio 可在 WP-01 契約凍結、WP-02 fixture 存在後分支並行。
- WP-05 依賴兩者，WP-06 聚合其 state，不要 UI 先引入 player SDK。
- WP-08 的雲端暫用 FakeAuth/Emulator；WP-09 的競態在 Stage 3 再做真實跨裝置交錯測試。
- WP-11 Native Adapter 與 WP-12 ImportReconciler 要有 fake gateway，不能以 iCloud GUI 操作當唯一測試。
- 不以程式碼行數或 token 使用量當完成標準，只看行為與驗證證據。

## WP-35 — Adaptive App Shell & Navigation Redesign
- 相依：WP-21、WP-22、WP-32.6、WP-33、WP-34。
- Phase 1：隔離互動原型、跨尺寸與明暗設計驗收；已完成工具驗證，待使用者確認。見 [交棒與截圖](agent/wp-35-adaptive-app-shell/README.md)。
- Phase 2：正式 Native/Web Shell 接入完成（34 Flutter 測試通過、Chrome 本機未登入驗收）；Phase 3 已接續。
- Phase 3：正式雲端直接列表、即時篩選、續播與離線下載整合（39 Flutter 測試通過、Chrome 本機未登入驗收）。
- Phase 4：正式持續播放與桌面工作區、單字庫原句 ID 碰撞修復（119 Flutter 測試通過）；待正式帳號驗收。
- Phase 5：實際帳號與裝置驗收、發布；不得重寫底層同步或資料契約。

## WP-36 — Offline-first Playback & Firebase Read Optimization
- 相依：WP-33、WP-34、WP-35。
- P0 Hotfix：同步同意撤回只阻斷雲端請求與遠端串流；保留已下載音訊、本機字幕、Learning Content、進度及 Outbox。帳號切換仍卸載播放器。
- Phase 1–2：以已驗證本機快照與資源完整性為準，避免開啟完整下載教材時逐資源重讀 Firebase；缺漏或已知更新才 hydration。保留中央增量同步及獨立進度同步。
- Phase 3：以請求計數、離線／撤回同意／帳號切換回歸及實機驗證為發布條件，不將整體背景同步宣稱零讀取。

## WP-38 — Cross-platform Google Analytics
- 對話原標識 WP-36.1–36.3；因主線 WP-36 已用於 Offline-first Playback，本交付改列 WP-38，避免覆蓋其他工作包。
- 既有 Firebase GA4 Property；Android/iOS/Web 共用 Property；統一 AnalyticsService、9 項無自訂個資參數事件，正式環境 Release 啟用，macOS 不主動啟用；手動同步才記錄結果，不新增 Firestore 讀寫。
- Web Analytics 使用獨立 JS 模組與原有 Firebase App，SDK 動態取得 Measurement ID；Auth 程式碼不變，Secret Review 正式暫存預檢通過。
- 驗收：001eb36 基準上的 Android Release APK 與 iOS Release 未簽章建置及產物 App ID 核對通過；b3c307d 基準上的正式 Web 建置及 Chrome elp_app_ready HTTP 204 通過。8bdc61d 整合後靜態分析 0 issues、38 項目標測試通過、Architecture Gate 0 blockers/14 warnings。先前 7 項 Golden 失敗與當時基準一致。
- 尚待實機驗收：Android/iOS 事件、iOS 簽章與安裝、macOS 建置（執行中斷）、GA4 報表入庫（Realtime API 缺 Analytics OAuth scope）；未部署 Firebase、未建立額外雲端資源。
