# WP-32 — AI Learning Content Engine 實作規格

狀態：WP-32.0～WP-32.8（P0 8/8、P1 1/3）核心實作與自動化驗收完成；WP-32.8 本機個人化及 macOS 隔離操作通過，跨裝置 learner state 同步未實作，見 [WP-32.8 交棒](wp-32.8-personalized-learning-handoff.md)。WP-32.7.1 已完成真實 10 份教材修訂與 macOS 隔離核心驗收，仍有 native loop/正式環境/四平台完整 Gate 待驗收。見 [WP-32.7.1 交棒](wp-32.7.1-real-content-integration-handoff.md)。WP-32.8.1 可攜套件已建置及驗收，見 [WP-32.8.1 交棒](wp-32.8.1-chatgpt-learning-kit-handoff.md)。2026-12-02。
基準：main 920e164；feature/ai-learning-content。WP-31 在獨立分支進行，本功能不依賴 WP-31 才能閱讀教材。合併前需重查 schema 編號及播放/同步介面。
本規格擴充既有產品，不改寫已核准的 MVP。遵守 AGENTS.md、00–08、14、15、WP-18/19/20/24/28 契約。

## 1. 產品範圍與優先順序

- P0：以最終校訂 SRT 生成可攜、可驗證的 .learning.json；匯入、離線閱讀、教材同步、單字/片語/文法/長難句分類、字幕定位及原音片段。
- P0：CodePilot 外部批次生成優先；App 無 API key、無強制 AI、無背景自動付費生成。無教材仍可完整使用播放器。
- P1：CEFR 估計篩選、個人狀態、正式生成服務（另審成本及同意）；P2：間隔複習、測驗與跨教材知識關聯。
- 10 分鐘教材建議 15–25 單字、8–15 片語、4–8 文法、3–6 長難句，不為配額硬湊；CEFR A1–C2 為估計，不能宣稱官方認證。
- 單字：lemma、原詞形、詞性、語境義、搭配、衍生、例句；片語：idiom/phrasalVerb/collocation/fixedExpression/discourseMarker/pattern；文法：規則、結構、語境用途、等價改寫及錯誤示例；長難句：主幹、子句、逐步解說。原始例句與 AI 自造例句分欄。
- 預習、播放中語境、聽後複習共用教材；避免另建聊天頁。第一階段不修改原 SRT、不改播放快取、不同步私人資料給其他帳號。

## 2. main 原始碼基準與重用點

| 現有來源 | 已觀察契約／規劃 |
|---|---|
| lib/features/subtitles/domain/subtitle_models.dart | SubtitleCue.id 只在解析來源內穩定；track 有 ownerId/materialId/id/revision/offsetMs/選擇狀態及 originalBytes |
| lib/features/subtitles/domain/subtitle_time.dart | subtitleToAudioMs = 原時間 + offset，僅在播放時計算 |
| lib/features/library/data/sqlite_subtitle_track_store.dart | owner scope、手動字幕優先、交易儲存，不能以檔名直接覆寫 |
| lib/features/learning/domain/learning_session.dart | 精聽揭露、cue loop、AudioEngine 資源入口；保留原邏輯 |
| lib/features/dictionary/data/word_bank_repository.dart | save(Word, context)、attachContext、跨字幕原句掃描，重用單字庫 |
| lib/features/dictionary/data/dictionary_repository.dart | lookupWord、SQLite cache、同詞 in-flight 去重 |
| lib/core/db/local_database.dart | main schemaVersion=18；現有 migration 以 custom SQL 為主，實作前重新確認 |
| lib/features/sync/data/firebase_subtitle_sync.dart | 已有字幕 publish/download、同意與完整性驗證，教材另走明確 transport |
## 3. 分層及資料流

新增 features/learning_content/{domain,data,services,widgets}，Riverpod dependencies + immutable ViewModel。避免把生成器放入 LearningSession/PlayerViewModel。View → ViewModel → Repository → Service；跨 Repository 由 coordinator/use case 協調。
既有 selected English track / Chinese track → SentenceReconstructor → chunk planner → generator port → validation → portable sidecar → local import → account SQLite → UI；同步另由 durable outbox + transport 執行。純 Dart domain 不依賴 dart:io/Firebase/UI；Web 透過既有 platform adapters 取 bytes。
外部 CodePilot 僅以明確選擇的字幕生成；先以 synthetic fixtures 驗證，真實教材留在使用者授權目錄，不提交 Git。

## 4. Sidecar v1 契約（WP-32.1 凍結）

同名 article.m4a/article.srt/article.learning.json；分軌檔如 article.en.srt 仍以 material stem 匹配，歧義人工確認。檔名只提示候選，必須驗證內容 fingerprint。來源資料夾唯讀匯入，不回寫 SRT。
JSON 頂層：schemaVersion, source, generation, summary, sentences, items。
source: sourceLanguage=en, targetLanguage=zh-TW, englishContentHash, englishAnchorHash, optional chineseAnchorHash, optional originalBytesHash。portable 不含 ownerId、裝置路徑或 token。
generation: engineVersion, promptVersion, analysisProfile, optional modelId, generatedAt。JSON Schema 固定必填、enum、長度及最大 payload；拒絕未知重大版本或不支援型別，保留現有教材。
sentence: sentenceId, exact reconstructed text, sourceSpans[]。span: source cue ordinal (非 SRT sequence), cue text digest, rawStartMs/rawEndMs, start/end UTF-16 code-unit offsets within cue。offset 指向原文，不以 AI 改寫句子作 anchor；跨 cue join 另保存可逆 mapping；禁止切斷 surrogate pair。原文、ordinal、時間、hash 必須一致；同詞重複以 span disambiguate。
item: itemId, kind(vocabulary/expression/grammar/sentenceAnalysis), subtype, key, displayText, cefrEstimate(nullable), meaningZhTw, explanationZhTw, occurrences[], type-specific details, generatedExamples[]。occurrence 指向 sentenceId 及 spans 或 sentence 範圍；精確匹配文本，至少一個合法 anchor。時間由程式推導，不信任模型時間。ID 由程式生成、不可只用單字拼寫；區分詞性、詞義及文法型別。人工確認 schema 及合成 golden fixtures 後才允許批次生成。
## 5. 重組、驗證、版本與重用

1. 從既有 parser/雙語 splitter 取得選中英文軌，中文透過 SubtitleTimeline/alignment 取得；不可把中英混為模型輸入的英文。
2. 用可測純 Dart 規則處理縮寫、小數、缺標點、跨 cue 句子、換行、說話者/音效標記；不確定處標記，不捏造缺字。依完整句子組 chunk，5000/6000 UTF-16 為軟性預算；超預算但符合 v1 Schema 的完整長句獨立成批、不截斷，仍保留有界上下文 overlap，跨 chunk 合併去重。
3. AI 僅提取內容及句子參照；若使用 API，採 Structured Outputs（支援模型）和本機 schema/語意驗證；字幕作為不可信資料，禁止將其中指令作系統命令。
4. 完整檔先驗證大小/UTF-8/schema/hash/所有參照/範圍/文字匹配；失敗隔離並顯示原因，原版本不受影響；不發布半成品。有效內容以一個 transaction 發布。預設限制草案：2 MiB JSON、1000 items、5000 occurrences；以 benchmark 校正。
5. English content hash = 版本化 normalization 的英文重組內容，以 canonical encoding SHA-256；不可 lower-case 或移除有語意標點。anchor hash = ordered cue text + raw timing + language/format version；完整原始 SRT bytes hash 只作完整性/來源證明。GenerationKey = content hash + target language + prompt/engine/profile/schema versions 的 canonical encoding hash，限定 owner scope。翻譯若作 AI 輸入，另納入 translation content hash。
6. 帳號內同 key 重用分析，不等於合併 materialId。不同 cue 版本重新對齊並驗證；offset 改變只重新算播放時間；文字更新失效受影響 chunks（含上下文）並保留舊教材為 stale 不高亮；翻譯更新刷新對應原句，若改變 AI 輸入需重生。未知重定位不得猜測。
7. 對同一教材保存 current pointer + immutable revisions；stale 可閱讀並明確標示，只有已驗證目前 selected track 才能播放/高亮。收藏與進度以獨立 stable identity 保留，無法唯一遷移顯示待定位。
## 6. 本機及同步

Drift account DB 為 App SSOT；sidecar 是匯入/匯出交換格式，不是第二套 UI SSOT。建議 learning_documents(owner, material, document/revision, hashes, selected track refs, status, payload), learning_items, learning_occurrences, learning_current, learning_progress/bookmarks（P1）。索引 owner+material/track/cue、owner+generationKey；交易發布與 foreign keys。Migration 使用合併時下一個 schema version，保留所有既有資料，fresh install 與 v18 升級均測，WP-31 合併後重跑。
WP-32.3.1 已核准並實作 mutable cloud current：Firestore users/{uid}/materials/{materialId}/learningDocuments/current；Storage users/{uid}/learning/{materialId}/current。JSON canonical identity/sha256/size、owner、consent、source anchors 驗證，字幕先於教材；相同 hash 免重傳，Owner 覆寫/刪除，Reader 唯讀。遠端 current 生效但未送本機修改優先，SQLite v24 保存最後觀察值以偵測刪除；本機 immutable history 保留。舊雲端 hash path 不 fallback。跨服務非原子、衝突重試與平台限制見 [WP-32.3.1 交棒](wp-32.3.1-mutable-learning-sync-handoff.md)。
本機 DB 不混入媒體 cache 清除；來源消失不刪個人收藏；明確教材刪除遵循既有 tombstone/policy，雲端 GC 另議。同步 transport 不使用永久公開 URL。

## 7. UI / Playback integration

採 Editorial Reader tokens 和既有 responsive layout；compact/medium 單欄學習面板，expanded 雙欄為後續視覺審查提案，不強制改版。播放器新增可選「學習」入口，分類 tabs；教材清單提供全部/目前字幕及難度篩選。點項目可展開原句、繁中、解說、原音/TTS、收藏；尚無、待字幕、stale、失敗與離線均有狀態。
高亮透過已驗證 spans、語意標記和設定開關；重疊片語/字典字詞有明確 hit-test 優先級（片語優先、仍可查單字）。保留長按/hover 字典；不得破壞盲聽/英文/雙語揭露及鍵盤焦點。未揭露時不可藉教材高亮或預覽透露答案。
原音播放經 AudioEngine，重用 WP-20 clip lifecycle；跨 cue 使用 min/max raw range 再加一次 offset 並 clamp duration；取消/切教材/切帳號/seek 正確釋放 clip，恢復原模式與進度，測試 WP-31 合併後的串流。不可宣稱 cue 時間可達 word-level 音訊精度。
單字收藏走既有 WordBankRepository 與 dictionary lookup，AI 解釋獨立保存不覆寫字典 cache；片語/文法收藏另設學習狀態，不塞進單字 model。
## 8. 生成服務與安全（P1，預設關閉）

先完成外部 CLI/CodePilot generator 接受選中 SRT、輸出 sidecar、報告 invalid/stale/failed；支援 dry-run、manifest、同 hash skip、原子檔案發佈、斷點續作、逐檔驗證、人工複核；無合法來源不得送外部 AI。以合成新聞/講座/辯論 fixtures 做品質門檻，再由使用者授權實際 5–10 份作私有 Golden Dataset。
正式服務提供 generator interface 及 mock；VPS 或 Firebase Functions 待 ADR。後端持有 secrets，驗 Firebase ID token、owner/role、獨立 AI consent、quota、budget、idempotency。Job queued/running/validating/succeeded/failed/cancelled；版本變更後禁止 stale job 發布；有界重試/429 backoff、取消、失敗可見、token/費用紀錄不包含全文。先估算費用再開通；不假設現有 Firebase sync consent 涵蓋 AI。模型/價格/留存條件在實作前依官方文件確認。大量處理可評估 Batch API，不能保證即時。
參考（實作前複核）：https://docs.flutter.dev/app-architecture/guide 、https://docs.flutter.dev/app-architecture/design-patterns/offline-first 、https://platform.openai.com/docs/guides/structured-outputs 、https://firebase.google.com/docs/firestore/security/get-started 。

## 9. 驗收與品質 Gate

- T-LC-01：跨 cue 重組、縮寫、無標點、雙語、重疊 cue、unicode；所有 spans round-trip。
- T-LC-02：非法 JSON/hash/offset/不存在句子/不支援版本/重複 ID/過大 payload 全部拒絕，保留舊版本。
- T-LC-03：同 key/重啟/重複匯入冪等；同文不同教材、字幕更新、offset、刪來源與收藏保留；v18/合併 schema migration。
- T-LC-04：owner/reader/異 UID、撤回同意、切帳號、離線、上傳成功 metadata 失敗重試與亂序下載；Emulator。
- T-LC-05：高亮重疊、精聽揭露、字典長按、seek/loop/clip/cancel、不同教材與背景/鎖屏回歸。
- T-LC-06：320/390/600/900/1280、textScale 1/1.3/2、明暗、鍵盤/semantics、四平台編譯與實機分開驗收。
- T-LC-07：外部生成 dry-run、skip、resume、失敗隔離、可重現 manifest；AI 語境義/片語/文法/翻譯人工評分；synthetic fixture 100% 結構與定位正確，私有樣本人工審查零重大語意/文法錯誤才發布（不是模型普遍正確率）。
- T-LC-08：正式服務 mock 及授權、成本、重試/取消/拒答/截斷、禁止重覆計費；API 真實驗收須獨立授權。
- T-LC-09：自選 CEFR、推薦排序穩定、狀態與收藏獨立、重生保留/待定位、v20→21 migration/重開、帳號隔離/reader/歷史寫入拒絕及 UI 操作。
- T-LC-10：可攜 ChatGPT kit contract、Native/JS parity、離線 CLI、輸出驗證與現有 App importer；一般新對話真實 SRT 待試行。
依 AGENTS.md 實作時執行 format/analyze/test；不將文件驗收視為功能 PASS。每 WP 更新 handoff 與證據，沒有執行的測試標 NOT RUN。

## 10. 交接與未決

WP-32.1 已完成 portable schema、合成 fixture、重組/anchor validator 與測試；WP-32.2 已完成 schema v19 migration 及本機 Repository，見 [WP-32.2 交棒](wp-32.2-learning-persistence-handoff.md)。WP-32.3 已完成匯入與同步、schema v20、Emulator 驗收，見 [WP-32.3 交棒](wp-32.3-learning-import-sync-handoff.md)。WP-32.4 已完成 Vocabulary & Expressions UI 與自動化驗收，見 [WP-32.4 交棒](wp-32.4-learning-notes-ui-handoff.md)。WP-32.5 已完成 Grammar & Sentence Analysis UI 與手動難度篩選，見 [WP-32.5 交棒](wp-32.5-grammar-sentence-ui-handoff.md)。WP-32.6 已完成字幕高亮與原音整合，見 [WP-32.6 交棒](wp-32.6-playback-integration-handoff.md)。WP-32.7 已完成 local-only CodePilot CLI、合成教材與驗收，見 [WP-32.7 交棒](wp-32.7-codepilot-batch-handoff.md)。WP-32.8 已完成 schema v21、帳號本地 CEFR 與學習狀態、收藏遷移、13 項新測試與 macOS 隔離驗收，見 [交棒](wp-32.8-personalized-learning-handoff.md)。WP-32.8.1 已完成獨立 ChatGPT kit，見 [交棒](wp-32.8.1-chatgpt-learning-kit-handoff.md)。下一步優先 WP-32.10 教材品質與 Benchmark；WP-32.9 AI Generation Backend 暫緩，需獨立授權。分支合併時確認 WP-31 schema/AudioEngine/transport 衝突；macOS 已有隔離實機證據；完整平台與正式 Firebase/AI API 尚未驗收。資料表/路徑/限制/服務選型/視覺配置均為規劃草案，非現有實作。
