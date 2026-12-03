# 精聽模式與跨尺寸 UI

> 2026-11-27：視覺與元件規範以 [Editorial Reader v1.0](15-editorial-design-system.md) 為準；本文件保留學習行為與流程契約。實作、驗收證據與未完成項目見 [WP-22 交棒](agent/wp-22-editorial-handoff.md)。

## 1. 頁面
`LibraryScreen`：教材列表、下載/同步狀態、播放清單綁定入口、最近進度。
`PlayerScreen`：播放控制列、字幕區、模式切換、單句循環、倍速。
`BookmarksScreen`：依教材查看收藏句、點選重播。
`SubtitleSettingsSheet`：自動/手動字幕、語言軌、±offset。
`AccountSyncScreen`：登入、同步狀態、出錯重試、下載設定。
`FolderBindingScreen`（Mac）：授權 folder + 綁 playlist。

## 2. Responsive UI
播放器在手機與桌面皆使用一欄，桌面限制閱讀寬度，窄視窗的播放及字幕工具可換行。逐句字幕清單佔用剩餘高度。教材庫依可用寬度切換導覽。版面以視窗約束決定，並維持縮放字體可讀性與螢幕閱讀器語義。

## 3. 精聽狀態機
```text
normal
  └─ enterIntensive → blindListening
blindListening
  ├─ revealEnglish → englishShown
  ├─ replay → blindListening
  └─ nextCue → blindListening(newCue)
englishShown
  ├─ revealChinese → bilingualShown
  ├─ replay → englishShown
  └─ nextCue → blindListening(newCue)
bilingualShown
  ├─ replay → bilingualShown
  ├─ resetCue → blindListening
  └─ nextCue → blindListening(newCue)
```
精聽模式「顯示字幕」只更改 `LearningSession`，不重建播放器。離開模式恢復一般字幕設定；切換下一句時遮蔽狀態回到 blindListening。無中文可用時顯示「未提供翻譯」而不空轉。

## 4. 字幕顯示
`SubtitleVisibility`: `bilingual`, `englishOnly`, `chineseOnly`, `hidden`。
- 點字幕卡只播放該句，抵達句尾即暫停。單句循環由獨立按鈕控制。字幕清單跟著目前播放句捲動。
- WP-06.1：目前 cue 是唯一 Active UI 來源，播放狀態改變時背景、播放圖示立即更新；一般字幕列預留收藏操作空間，不因 Active 切換改變高度，精聽遮蔽及翻譯切換仍可改變內容高度。近距離使用 160ms easeOutCubic；未建立的遠距 cue 依確切 index 重新錨定 Flutter lazy slivers，取消過期請求，確認目標可見後才記錄完成。手動瀏覽不會自動捲動，回到播放位置取最新 cue；見 [交棒](agent/wp-06.1-transcript-follow-handoff.md)。
- 工具列與設定面板共用一般字幕設定。精聽模式依目前揭露階段顯示當前句，其他句保留時間但遮蔽文字。
- 點收藏：收藏以 cue anchor 記錄；將 track 更新後需要重定位，不可假設舊 cue index 不變。
- 下載中、缺翻譯、登入過期、衝突均有明確狀態，不單用 Toast 導致訊息消失。

## 5. 使用體驗與無障礙
- 觸控最小可點區、Semantics label、文字對比、Dynamic Type、鍵盤 Space play/pause、左右方向鍵移動上一句/下一句（需避免文字輸入時搶鍵）。
- 進度列拖曳要節流，pointer 放開後 Seek；未載入 duration 不顯示可操作進度條。
- Mac 支援滑鼠捲動、焦點順序、鍵盤控制；iOS/Android 適配安全區、系統字體大小。
- 任何設計優先能以 Flutter Widget Test 驗證；UI 不能直接寫 Firestore 或檔案監控。

## 6. Widget 驗收
- 320dp 等效窄視窗 / 桌面 1280×720 / 大字體 / 繁中介面。
- 點句子呼叫 ViewModel 命令一次；切換字幕模式保留原播放位置。
- 模擬字幕缺漏與同步錯誤可正常渲染。

## 7. WP-05 LearningSession 實作契約
- `LearningSession` 為純 Dart controller，綁定單一教材的英文軌及可選中文軌；只依賴 `AudioEngine` 和既有字幕 Domain，不依賴 Widget 或播放器 plugin。
- `LearningSessionState` 是不可變快照：mode、phase、有效字幕顯示模式、目前英文 cue、對齊的中文 cues。`states` 訂閱先收到當前值。
- 精聽揭露嚴格依 blindListening → englishShown → bilingualShown；提早揭露中文不改狀態。沒有翻譯時仍可揭露，View 可顯示「未提供翻譯」；播放在 cue 空檔時不顯示缺翻譯提示。
- `replay()` 從目前英文句重播，不改揭露狀態；有啟用句循環時沿用循環。`setCueLoopEnabled` 控制目前句循環。`playCue(cueId)` 切換到指定句並播放；`nextCue()` 依英文 cue 音訊時間順序前進。切到另一句時退出舊 loop 並在精聽模式重設遮蔽；重播同一句保留已揭露狀態。
- 英文 cue 同步仍交由 `SubtitleSynchronizer.at`。句播放區間依既有 positive `offsetMs` 顯示延遲規則換算為 `[startMs + offsetMs, endMs + offsetMs)`，並限制在媒體 duration 內。無效/空區間不操作播放器。
- Session 確認 AudioEngine snapshot 的 `materialId` 與字幕軌一致後才執行 cue 命令；會取消自己的 snapshot 訂閱，但不擁有或 dispose `AudioEngine`。`LearningSessionFactory` 透過 Riverpod 提供建立入口；使用者負責 dispose session。
- T-LEARN-01..05 對應測試見 `test/features/learning/learning_session_test.dart`；具體驗收與未測項見 [WP-05 交棒](agent/wp-05-handoff.md)。

## 8. WP-06 Player / Library 實作契約
- `LibraryPage` 透過 `libraryViewModelProvider` 讀取帳號範圍內教材；使用既有匯入入口加入本機音訊，選取教材後進入 Player。寬度低於 900dp 使用單欄，否則顯示導覽側欄與受限寬度內容。
- 原生與 Web 教材庫共用「＋」選單。「匯入字幕」先選本機教材，再選 SRT，沿用播放器的自動辨識及手動選軌。雙語字幕兩軌在同一筆交易內儲存，本機來源教材的字幕也在該交易中依既有規則排入同步佇列。
- 「新增資料夾」建立目前帳號的 App 分類。首頁顯示頂層資料夾與未分類教材。資料夾與教材均可由三點選單重新命名、移動或刪除。每份教材仍可透過「加入教材」加入多個分類。分類的跨裝置規則見 [同步規格第 8 節](06-cloud-sync.md#8-教材分類名稱與刪除同步)。
- 教材的三點選單可進入「多選」，勾選同一頁的教材後按「刪除所選」。確認後由同一筆本機交易寫入既有教材刪除標記，並隨帳號同步。保留媒體檔與學習紀錄。唯讀帳號無批量刪除操作。
- `PlayerPage` 只呼叫 Riverpod `PlayerViewModel`。ViewModel 經 `MaterialPlaybackLoader` 驗證教材 owner、查詢 app 私有音訊副本及字幕軌，再透過 `AudioEngine` 播放；Widget 不依賴 just_audio、檔案 API 或資料庫。
- Player 在手機與桌面使用同一欄布局。教材名稱只出現在頂部導覽列，播放區集中進度、播放/暫停、上一句、下一句、倍速、句循環與精聽操作。語言切換和字幕設定集中於逐句字幕工具列，字幕清單使用剩餘視窗高度。Space 播放/暫停、右方向鍵下一句。
- 一般字幕顯示模式只存在目前 Player session；變更時更新 LearningSession，不 Seek、不改播放位置。字幕軌選取及毫秒 offset 仍呼叫既有 `MaterialRepository.saveSubtitleTrack` 持久化；手動指定透過既有 `manual` 旗標，不覆寫 WP-03 的手動優先規則。套用軌道設定時重建 LearningSession，不重載或 Seek 音訊。
- 缺少字幕、翻譯或音檔時顯示明確狀態；字幕缺席時播放器可繼續使用 AudioEngine。WP-06 不包含書籤、背景播放、雲端同步、進度保存及 iCloud 監控。
- 驗收證據見 [WP-06 交棒](agent/wp-06-handoff.md)：Widget tests 驗證窄手機、桌面、大字體、點句只送一次播放命令及切換可見模式保留播放位置。

## 9. WP-07 Bookmark 實作契約
- 收藏目前英文 cue，anchor 保存 `trackId`、`trackRevision`、`languageTag`、`cueId`、原文及已套用 track offset 的音訊時間區間；anchor 是歷史快照，不因字幕匯入而被覆寫。
- 收藏以 owner/material 範圍落在 SQLite `bookmarks` 表。移除採本機 tombstone，重開 app 後仍保留有效收藏；Favorites 依最新已選字幕軌計算播放目標。
- 定位順序：相同 track/revision/cue identity；再用正規化文字匹配並以區間重疊、中心距離排序；文字改寫時以至少覆蓋較短區間 50% 的唯一時間重疊 cue 作 fallback。候選同分或沒有候選時標示 ambiguous/missing，收藏資料不刪除，也不自動 seek。
- Favorites 的有效項目開啟 Player 並從定位後 cue 播放；無法定位的項目可保留及移除，不能猜測相近序號。WP-07 不同步雲端；同步墓碑/outbox 屬 WP-08 之後。
- 詳細決策與測試證據見 ADR-025 及 [WP-07 交棒](agent/wp-07-handoff.md)。

## 10. WP-23 教材庫歷史與字幕可見性
- 原生及 Web 教材庫提供「播放紀錄」入口。播放紀錄列出目前本機帳號中曾播放教材的最近 checkpoint，每份教材一筆、按 `last_played_at_ms` 新到舊排序；選取後直接開啟 Player 並自動從該教材已保存位置播放。已刪除或不在目前帳號教材庫的教材不顯示。
- 現有 `playback_resume_state` 是每個 owner/material 一筆，因此此頁是「最近播放過的教材」清單，不是每次播放 session 的事件稽核紀錄。無需 schema migration；遠端同步沿用 WP-21 progress checkpoint 契約。
- 教材列直接顯示字幕語言與來源檔名，並保留下載/同步狀態；摘要由 `MaterialRepository.listMaterials()` 批次讀取，不載入 cue 文字，也不逐列查詢。
- 使用者可切換「全部教材」和「依字幕分類」。後者依是否有任何字幕軌切成「有字幕」及「無字幕」兩組；資料夾、匯入進度和雲端下載進度仍顯示。分組時以清單呈現以保留分組標題與順序。
- 視覺沿用 Editorial Theme、`EditorialListRow` 與 `EditorialPageHeading`；保留系統字體縮放和鍵盤/觸控語意。測試與驗收紀錄見 [WP-23 交棒](agent/wp-23-handoff.md) 及 ADR-038。

## 11. WP-32.6.1 Integrated Learning Workspace（P0）
- 播放頁使用三個可見入口：逐句字幕、單字片語（單字／片語）、文法解析（文法／長難句）。共用單一 PlayerViewModel、AudioEngine 及底部 PlaybackControls；切換 Tab 不 Seek、不 reload、不暫停原音。字幕清單保留 widget 生命週期與跟隨狀態。
- 既有 LearningNotesPage 支援內嵌與原完整頁；完整教材由更多選項進入。內嵌版預設收合次要篩選、版本與進度控制，仍可展開，錯誤、唯讀及過期提示保留。
- 字幕行內底線保持 vocabulary/expression 原本的 overlap policy。獨立的本句學習重點選單可進入所有四類經 validated occurrence 索引的教材，不替整個長難句加底線。直接進入時優先顯示選中教材，保留完整分類入口。
- 教材「定位原文字幕」透過既有 learningClipRangeProvider 驗證帳號、教材 current 版本、軌道 hash、offset 與 occurrence；成功才呼叫 seekTo 並返回字幕、重新跟隨，失敗不跳轉。不取代既有原音片段試聽及復原流程。
- 精聽或遮蔽時停用教材入口、回到逐句字幕，不透漏答案；帳號切換、教材版本／軌道變動保留既有 guard。
- 字幕操作列（播放、時間、翻譯、教材、收藏）移至正文上方；收藏仍預留同列空間。自動跟隨 anchor 由 42% 改為 35%，近距離優先確認完整可讀，長距離沿用 WP-06.1 exact lazy-sliver index。
- P0 維持跨平台單欄；雙欄 adaptive pane、播放器收合及額外閱讀偏好留至後續。驗收見 [WP-32.6.1 交棒](agent/wp-32.6.1-player-workspace-p0-handoff.md)。

## 12. WP-32.6.2 Player UI/UX V2.1
- 既有字幕樣式保留；未標記 layout v2 的偏好首次升級預設精簡播放器。新選擇依原 local preference 儲存，使用者仍可展開；精聽時必要控制完整顯示。
- 精簡模式保留進度、速度、上一句、重播、播放／暫停、下一句及展開。模式與精聽在展開時顯示。
- AppBar 48px、三主 Tab 與語言區 44px 基本觸控目標；語言控制改為分段色塊。字幕卡 44px 操作列、12px metadata、教材 icon 與數量同列（不再浮動），正文保持可自訂字級，預設行高 1.35、間距 8；既有自訂值不重置。
- 393×661 Chromium fixture：頂部 136、字幕 424、分隔 1、精簡播放器 100 logical px；展開時字幕 359、播放器 165。320×600 仍保持 active cue 完整顯示。
- 截圖是實際 Chromium 行動 viewport 渲染，不是 Golden 或真實手機 Safari。實體 iPhone 不可用；正式登入／音訊與 iOS Safari 尚待人工驗收。見 [驗收](agent/v2.1-visual-qa/README.md)。

## 13. WP-32.6.3 Contextual Learning Bottom Sheet（V2.2）
- Level 1：底線開啟固定 itemId／occurrenceIndex；教材數量按鈕直接開啟固定 cueId 的四類教材清單，不再使用 PopupMenu 或直接切換 Tab。
- Level 2：共用 ContextualLearningSheet 以 Flutter showModalBottomSheet + DraggableScrollableSheet 呈現，獨立 ListView controller，初始 72%、最小 55%、最大 95%，可拖曳、明確展開／收合及關閉。重用 LearningNotesPage / 原有個人化、原音片段、字典、TTS 元件，聚焦單一原句 occurrence、第一個例句及至多兩個長難句拆解步驟；完整內容在 Level 3。
- PlayerViewModel 以單次 pause ticket 借用暫停狀態，不 reload、不 seek；退出時先停止原音／TTS，再在同一有效帳號、教材、軌道、索引、播放 session 與 route 下恢復原本播放。已暫停不自動播放；外部播放、明確 transport、生命週期、帳號或過期索引可撤銷 ticket。明確定位才允許 seek，沿用 validated clip range。原音試聽仍使用既有 restore checkpoint。
- SubtitleTranscript.followSuspended 是暫時覆蓋狀態，保留 _following/manual offset；關閉後只在原本 follow 啟用時定位最新 cue。Level 3 隱藏字幕時也停止捲動；明確原文定位才重置定位 anchor。overlay 不插入 item、不改 row height、不重建 list。
- Level 3 預設不跟隨；保留整篇教材、聚焦解析及完整分類入口。精聽／遮蔽／中文-only 仍不可從字幕開啟 contextual 教材。
- 帳號、英文/中文 track、索引及 documentId 必須仍有效；contextual UI 不使用 stale refresh data。Schema、Drift、Firebase、原始字幕及音訊引擎不變。
- 視覺沿用 Editorial tokens；未改 V2.1 字幕／播放器正常配置或舊 Golden 基準。實際驗收及風險見 [交棒](agent/wp-32.6.3-visual-qa/README.md)。

## 14. WP-32.6.4 Minimal Reading Workspace（V2.3）
- AppBar 48px，正常字體下三主 Tab 與字幕設定共用 44px 第二列；字幕語言 Dropdown 移至標題列。大字體允許換行，精聽時全域語言切換禁用。
- ReadingWorkspaceSpacing：page 12、card 8、正文額外 inset 4、翻譯間距 8、微間距 2、操作目標 44、教材欄 56。既有字級、行高、個人閱讀偏好保持。
- 卡片時間列僅顯示時間，active/play/pause 仍由圖示、背景及 Semantics 表達；翻譯、教材、收藏欄位預留固定寬度，無對應功能時不顯示可操作元件。
- 常駐播放器為固定精簡版，保留速度、進度、上一句、重播、播放/暫停、下一句；模式與精聽入口移至獨立 Modal Bottom Sheet，不增加 transcript 列高。精聽 reveal 及退出仍常駐必要控制。保留舊 compactPlayer 偏好序列化相容性，不再以該欄切換常駐播放器。
- 沉浸閱讀由更多選項開啟，隱藏三 Tab 列但保留標題、語言、播放器及退出按鈕；明確操作才切換，原 transcript element 保留。
- 393×660 正常字體：92+477+1+90 px，字幕區 72.3%；90px 保留兩列各 44px 觸控與 2px 底部留白，未達原 84px 理想目標。三輪實際 Chromium 截圖、設計審查與修正後停止視覺迭代。
- Level 2 外框 spacing 統一；Level 3 共用 Header/transport，但開始工作前已存在獨立教材內部重構，未改其內容程式及 Golden。完整回歸的四項獨立教材 Golden 不符待該工作整合。見 [驗收](agent/wp-32.6.4-workspace-qa/README.md)。

## 15. 三層式教材 UI（V1 內容相容）
- Lv1 快速列表、Lv2 原地展開、Lv3 獨立深入閱讀；四類依教學目標呈現，原音與例句重用現有資料，不修改 Schema。
- 三輪 Chromium 審查結束；整合發布回歸 556 PASS／5 SKIP／0 FAIL，詳見 [教材 QA](agent/wp-32.6.4-visual-qa/README.md)。
