# VPS 每日教材與清理操作
## 2026-12-26 起的隔日 Podcast

本節取代下方的 Windows 發布說明。全程由 VPS 執行。台北時間 00:20 的 `elp-newsroom-podcast-prompt.timer` 選取共用新聞並排除前七日用過的義項。00:35 的 `elp-newsroom-podcast.timer` 只處理昨天的選題及今天的刊期。使用 Gemini 生成與第二次審稿、Chirp3-HD 雙人配音、FFmpeg 完整解碼、雙語 SRT、Dart Learning Kit 以及 Coordinator 伺服器原生驗證。只透過原有 Publisher 發布。目錄服務每 15 分鐘同步，正式索引的內容摘要、教材 ID、音檔及字幕摘要均吻合後才回報 INDEX_CONFIRMED。

- 在 VPS 查詢 `systemctl list-timers 'elp-newsroom-podcast*'`、`systemctl status elp-newsroom-podcast.service`、`journalctl -u elp-newsroom-podcast.service` 與 `/var/lib/elp-podcast/last-run.json`。服務是 oneshot，完成後 inactive 且 Result=success 屬正常。
- NO_TARGETS 只接受當日明確的 SKIPPED 結果。缺少選題、日期不符、來源不一致會失敗。FAILED 先檢查日誌與身分授權。WAITING_FOR_INDEX 是已發布等索引，INDEX_PENDING 或 INDEX_UNAVAILABLE 請先確認 candidates 服務與讀權。一天一集，失敗依限額重試，保留既有稿件、音檔與收據。成本上限依程式估算，並非雲端帳單硬上限。
- 同日重跑用 `sudo systemctl start elp-newsroom-podcast.service`。若已有該日發布收據只重新核對索引。不要刪除 cache 或手動修改收據強制再發。生成服務與選題目錄分離。Windows 工作 ELP-Newsroom-DailyPodcast 已停用，本機只支援 `python -B tool/newsroom/run_windows_daily_podcast.py --dry-run`，仍會使用本機雲端授權及配額。
- VPS 生成身分為既有專用 Google 服務帳號 codepilot-original-worker。既有 Publisher 在隔離的 broker 容器內，僅透過該服務帳號上的 elpPodcastAccessToken 自訂角色取得 30 分鐘的短效憑證。該角色只有 iam.serviceAccounts.getAccessToken。未新增私鑰。生成容器不掛載 Publisher 私鑰、Docker socket 或 Windows 憑證。Coordinator 使用獨立的 elp-daily-podcast-linux-v1 身分與 bbc.pipeline 能力，經管理 API 註冊。enroll.mjs 僅在 Coordinator 容器內執行，輸出只可直接導向 root 專用的 /etc/elp-podcast/worker.json，權限 0600。不可輸出至終端、工單或 Git。
- 重新部署用 `python -B tool/newsroom/build_podcast_release.py <新的輸出檔.tar>` 建立白名單封裝。經驗證的 SSH 傳到 VPS，核對 SHA-256 後由 root 解至 /opt/elp-podcast/releases/<摘要>。保留 /var/lib/elp-podcast、/etc/elp-podcast、既有選題目錄與工具映像。cache 子目錄由 65532:65532 持有且權限 0700。從釋出目錄以 root 執行 `bash tool/newsroom/vps_podcast/activate.sh`，再確認 timer 已 enable 且 active。腳本保留上次釋出路徑及原始選題腳本。先跑測試與 dry-run，確定舊發布端已停止才啟動 timer。
- 回退先暫停生成 timer，確認沒有運作中的發布工作。以 /opt/elp-podcast/backup/previous-release 記錄的上一版執行 activate.sh，驗證後恢復 timer。不可雙邊發行。Podcast 詞彙打包透過 elp-newsroom-candidates.service.d/elp-podcast-terms.conf 指定增量版本，回退時只移除此覆寫並 daemon-reload。選題與其餘新聞編排沿用既有服務。
- 2026-12-26 完整驗收《更新住房福利與合規申報》orig_274bf865627747a1。50.97 秒、8 輪、3 筆已驗證的原新聞對照。Coordinator 記錄為 Linux 發布，伺服器驗證通過，正式目錄回讀與實際播放通過。同日重跑未改變狀態與收據。本次手動啟動 systemd 服務驗收，首次定時啟動待 12/27 凌晨。


## 每日與歷史教材共用流程（2026-12-22）

1. 排程讀取 Coordinator 只讀快照，取得已完成且通過正式共用發布的紀錄。只接受相同專案與來源 ID。新版舊版交接時以經過摘要固定的共用目錄作回補依據。個人目錄不參與出刊。晚到的歷史新聞可依實際上架日進入最新期，不改報導原始時間。
2. 主機只以已核對的 YouTube 影片 ID 向 i.ytimg.com 索取原片 maxresdefault.jpg，失敗改取 hqdefault.jpg。停用轉址，檢查格式及大小。將圖片放入這批專用快取。編排容器繼續無網路。封面來源網址和 SHA-256 留在 manifest。若核驗過的媒體內含實際影片軌，FFmpeg 取聽力重點句中段的一幀，忽略附加專輯封面及近全黑畫面。影片無法取幀時才用發行者縮圖，兩者以 manifest 的 coverSource 區分。沒有另行下載影片。無圖的純音訊 RSS 與原創節目產生原音波形。其他缺圖教材回到文字版面。
3. 匯出時核對工作、發布、品質憑證、原始音檔、字幕與 Kit。若舊 Dart 驗證只帶完整 report，另核對同工作、同品質紀錄指定的媒體驗證憑證、完整解碼、音檔摘要、報告內 Kit 與原始字幕摘要。缺證停該篇，禁止代填 PASSED。批次錯誤對半重試，單篇失敗寫入 inventory.json 的 skipped 與系統日誌 HELD。上游修正後重新發行，使來源版本變更。出現全批失敗應保留上次成功版本並追查，不可視為無新聞。
4. 語言模型交付的 topics 取自同一份 Kit，保留最多三項。guide.quote 指向一個完整雙語原句，缺可靠原句時省略。guide.cues 最多三個不重複字幕索引，優先有片語解說的句子並分散時間點。所有片語必須能在原文定位。題目證據不足保留聽讀版。跨篇複習比對原文可找到的相同多字片語。聽前導讀另以 Podcast 已註解的英文詞組或單字，在真實新聞逐字稿中比對完整詞界，優先片語。找不到就不顯示。這不保證語義相同。
5. 正式播放用平台完整原音，逐句練習使用 WAV。Debug 另產出帶摘要的連續 M4A，長度達 1,240 秒的教材只從正式帳號播放。正式發布器寫不可變物件，以條件更新切換索引。近三日使用 index，往期用 archiveJson 的台北日期與雜湊載入單日索引。所有歷史讀取及取用短音檔仍會查即時共用權限、來源版本與刪除標記。Debug 僅在存取設定有效時更新，最多保留 14 日、60 篇及 4 MiB 索引。Debug 錯誤獨立重試。
6. 一次性回補使用 run_vps_worker.py 的 --backfill 與 --catalog-pin，輸入已核驗的三日 retained catalog 和其 SHA-256，於隔離 replay 目錄建立舊期及近期。先不帶發布參數。比對來源 ID 集合、各期時間、封面、導讀、完整音檔、短音檔數與缺件，通過後使用相同版本的 publish_target 發布。請勿以部分回補清單取代整日。日常服務用 --publish-platform --publish-debug。變更前保留舊 service、程式和指標。回滾時先確認沒有後續發行，再用版本條件切換，保留已發行資料。
7. 驗收請由全新登入狀態測試首頁、往期、導讀跳句、原音連播、字幕拖曳、查詞和一句挑戰，撤銷或版本不符應拒絕發音檔連結。檢查 timer 最近一次狀態和 published marker 是否與 CURRENT 相符。僅本機測試成功無法證明 VPS 排程正常。

## 發布及驗證注意事項

- Debug 新版使用不可變的 debug-editions/active/indexes/<sha256>.json，指標文件 platformCatalog/v1/newsroom/debug 僅含摘要。舊 current.json 僅在指標尚未建立時相容。拒絕無工作階段的讀取。禁止把共用教材寫入 Git 或 Web 靜態資產。
- 新版本更新前，先記下 systemctl cat elp-newsroom-candidates.service 實際程式目錄和映像 ID。以本目錄的 run_vps_worker.py、stage_vps_editions.py、worker.py、worker_input.py、export_coordinator.py、check_issue.py、daily.py、compose.py、pack.py、review_gate.py、sources.py 與兩支 publish_vps_*.mjs 組成獨立版本。保留前一版與 systemd 設定。若 Publisher 自行更新，先確認 Newsroom 原本固定的映像仍存在，勿默默改成最新映像。
- 驗收重點是三日內的候選集合、明確隔離清單、所有活躍共用教材及往期、實際授權讀取與整段播放。檢查 inventory.json 的 skipped，單看 systemctl success 不能證明所有節目都已發布。確保至少一件原創節目能從 Podcast 分頁開啟並正常查詞、跳句。

## 發布路徑

Coordinator 與 Publisher 仍提供來源擷取、字幕、教材內容、原生驗證以及共用目錄所需的正式發布紀錄。VPS Newsroom 從完成且有驗證憑證的共用發布紀錄開始，再做逐句原音、封面、短題與閱讀練習。這個步驟可以遷移不同模型，因為輸入契約綁定產物和驗證憑證，沒有綁定 Codex、Muse 或 Gemini 的聊天。流程細節見 [DAILY.md](DAILY.md) 與 [WORKER.md](WORKER.md)。

- VPS 系統服務 `elp-newsroom-candidates.service` 與 `elp-newsroom-candidates.timer` 每 15 分鐘檢查已完成發布。透過讀取 SQLite 快照與原始檔案的唯讀掛載取材。用 Publisher 既有映像內的 Python 與 FFmpeg，編排容器禁止網路。每次完成留下版本化候選與證據。
- `stage_vps_editions.py` 必須核對發布紀錄、原生憑證、音訊、雙語字幕與 Learning Kit 雜湊。移轉既有共用教材時，可提供雜湊固定的共用目錄清單。正式目錄有時存入轉成標準格式的 Learning Kit，重新編排可使用有原生憑證的原版 Kit，音檔和雙語字幕仍須與共用目錄完全一致。
- 含可靠雙語原句的教材有原音挑戰或對聽。缺少適合出題的完整句子時，仍出刊逐句聽讀版，保留同一份教材和原音，不補造干擾選項或答案。
- 正式服務以 `--publish-platform` 執行 `publish_vps_platform.mjs`。每篇核對仍存在於共用目錄、沒有刪除標記，且相同音訊與中英字幕版本仍有效。只接已通過原生驗證和既有 Publisher 正式准入的素材。先新增不可變音檔、封面和索引，再用 Firestore 的更新時間條件替換 `platformCatalog/v1/newsroom/current`。同版重跑不重複上架，併發失敗保留前一版。工具保留編排覆核表，原生合格與程式驗收不等於每一篇有人盲聽。
- 正式 App 由 `readSharedNewsroom` 讀取同一份共用索引。瀏覽時不抓音檔，播放時再次檢查來源和字幕版本，再簽發 10 分鐘的該句原音網址。索引或服務暫時異常時保留原有共用目錄及播放器。正式 Web 用 `tool/deploy_platform_web.py` 建置及核對沒有私有資料的 Hosting 內容。
- `publish_vps_debug.mjs` 仍只供既有受保護的 Debug 頻道。正式排程不靠 Debug 網站、密碼或使用者電腦。初始移轉只在原始位元組完全相同時從同一個 bucket 的 Debug 封閉路徑複製，平常直接傳已驗證的新檔案。
- 私人教材的 Firebase 規則、媒體及字幕端點以實際登入 UID 驗證。特殊唯讀帳號也只會讀取自己的私人範圍與可登入帳號使用的共用目錄。其他裝置尚存的離線副本需使用更新後的 App 同步。

## 保留日期與已執行範圍

以台北今天和前兩天為保留區間。2026-12-20 的執行界線是 12-18 00:00。共用教材採正式發布欄位，缺少原始日期的舊遷移教材逐一以原始雲端音檔建立時間補證。私人資料使用可驗證的教材建立時間。掃描範圍是 Firebase 共用與各帳號私人教材。刪除前核對最新版本及同步投影能力。刪除後逐筆核查文件消失、tombstone 建立及共用目錄更新。取得上述範圍完整媒體、字幕及 Kit 的歷史引用，排除仍活躍的路徑後，以 Storage generation 條件刪除。Bucket 的 7 天軟刪除保留規則沿用。

本次為一次性正式資料清理。首頁取近三日，往期按台北日期取得，這不會替正式目錄新增每天自動硬刪除。禁止把全機暫存、其他應用程式的資料或仍受協調器引用的工件當作可丟棄檔案。

## 回滾和驗收

- 歷史流程備份包含 Compose 設定、實際容器版本與通過 SQLite quick_check 的快照，保留於 VPS 的 `/opt/migration/backups/workflow-coordinator-production/newsroom-before-20261220T091341Z`。配置含環境參數並留在 root 目錄。驗收報告不得匯出任何憑證或個人教材。
- 若只需停止新版候選，停用 `elp-newsroom-candidates.timer`，保留候選與審查證據，不需重建 Coordinator 或 Publisher。新作業的版本與實際 ExecStart 以 systemd 服務及部署回條為準。若新程式中途失敗，先查該服務日誌、剩餘容量與上一個已驗證候選。
- 正式 Web 已部署且經全新測試帳號驗證可從首頁開啟原音挑戰，使用後刪除測試帳號。2026-12-20 的正式 Hosting 為 7b9d9f9446dba40a，前一版 42dd4e36f6596af2。正式發行未重新散布原生安裝包。現行 VPS 已驗證新聞重建、媒體發布與後續同批不重複發布。原創與非 YouTube 轉接器只接已進共用正式目錄的驗證素材，本次沒有新發布的正式樣本可做端對端驗收。
- Debug 站只提供私人試用。不把歷史驗收快照交由正式部署，也不使用 Debug 密碼當正式帳號權限。

## V1 六項教材分析、`reviewLinks` 與 Muse D+1 Podcast（2026-12-23）

### 資料契約

- `analysis`（由 `tool/newsroom/analyze.py` 確定性產出，詞頻表 `tool/newsroom/lexicon_v1.json`）：
  - `version: 1`、`analyzer: "elp-1"`、`voice: "synthetic" | "authentic"`
  - 六大欄位：`pace`（`wpm`、覆蓋率、停頓）、`sentences`（句數、平均/最長句長）、`vocabulary`（`lexicon: "elp-core-v1"`、`total`/`top1000`/`next2000`/`properNames`/`unknown` 分桶加總一致性檢查）、`syntax`（`method: "clause-proxy-v1"`）、`preview`（試聽 cue 與時間碼）、`context`（背景前提與對應 cue）。
  - 缺證據時寫入 `missing`，禁止代填虛構分數；`check_issue.py` 會驗證 `analysis` 結構，App `news_catalog.dart` 忽略未知版本或分桶總和不符的資料並退回本機計算。
  - `backfill_analysis.py` 支援 `--dry-run` 與稽核報表，不更動正式指標或已封存憑證；`run_vps_worker.py` `version()` 雜湊已納入 `.json` 檔案。
- `reviewLinks`（由 `tool/newsroom/daily_podcast.py` 產出，狀態 `PENDING_INDEPENDENT_REVIEW`）：
  - 每筆綁定 `sourceMaterialId`、`sourceAudioSha256`、`sourceSubtitleSha256`、`sourceCue`、`targetCue`、`exactSpan`、`senseId`、`scenarioZh`、`whySameUseZh`、`voiceKind`、`availableFrom`、`verified`。
  - App 端 `matchVerifiedRevisit` 嚴格檢查來源雜湊、cue 邊界、`exactSpan` 子字串與 `availableFrom`，過期或未來日期會被排除，且不把 `revisit_new` 樣本混入舒適語速基準（`ComfortBaseline`）。
- 既有 `daily.py`、`publish_vps_debug.mjs`、`publish_vps_platform.mjs` 與 `firebase-functions/shared-newsroom.cjs` 透過物件展開保留 `analysis` 與 `reviewLinks`，不需更動正式 Cloud Function。

### 每日/重試/成本上限（Muse D+1 Podcast 規範）

- 每日上限：預設每日最多 1 集雙人情境 Podcast，每集 2–3 個經核對的真實新聞片語（不含個人私密複習紀錄）。
- 音訊規範：嚴禁由語言模型猜測時間碼；每輪 TTS 產出後須以真實解碼 WAV 長度重建 SRT 句界，再壓製單檔連續 M4A 與原音波形封面。
- 重試與熔斷：單句 TTS/合成失敗最多重試 1 次，整集失敗保留當日新聞出刊不阻塞流程；超過 Debug 限制（14 日、60 篇、4 MiB 索引）時停止寫入並警示。
- 費用控管：外部 LLM/TTS 呼叫需設獨立每日配額，目前尚未將 Coordinator `original_content_request` 接入 D→D+1 片語連結雙人對話範本。

### 部署與誠實狀態（2026-12-23）

- **Debug 已部署**：
  - 網址：`https://english-learning-player-auth--debug-6udrwkp4.web.app`（效期至 `2027-01-22T13:04:36+08:00`）。
  - 索引指針 `platformCatalog/v1/newsroom/debug`：`1c0a704d187bf0855330d9ca7a30a4a9ae6c058a3f060f085d438053f87f1998`（34 篇、568,664 bytes，含 33 篇回補 V1 分析 + 1 集真實合成示範 Podcast `orig_3f86d0d568bd81d5` / edition `663bae5f7663b2243b30`）。
  - **Debug 回滾指針**：`eac32dd28c4acba22dd741c89c4dfa99329c9ba6aa4bd2adcc9fed6a7634e7d3`（33 篇、532,349 bytes）；若需回滾，以 Firestore `currentDocument.updateTime` 條件將 `platformCatalog/v1/newsroom/debug.indexSha256` 切回上述舊摘要即可，不可刪除已發布物件。
- **正式環境未變更**：`live` Hosting 版本仍為 `0cd074a37d99694e`，`platformCatalog/v1/newsroom/current` 仍為 `0025f59dda885b35c9dc17257349c7169c1b12703c2b34076c451019ac0d723e`（`updateTime: 2026-12-22T20:48:37.156748Z`），未更動 Rules、Auth、正式 Cloud Functions 或 VPS systemd。
- **VPS 真實排程驗證（已完成 2026-12-25）**：
  - 現行不可變版本目錄：`/opt/elp-newsroom/releases/eea2e4547b64f7d45ca30780fef8a921a0495fd4915081eae7a8773e3d97c324`（保留舊版 `33361aeb...`、`307a81cb...` 與備份 `/opt/migration/backups/elp-newsroom-before-20261225T040035Z` 供回滾）。
  - `stage_vps_editions.py` / `export_coordinator.py` 已支援補證憑證格式 `recovery-explicit-v3-verified`（維持嚴格 `manifest_hash`、`nativeReceipt.receipt_id` 與 `dependency_hash` 三項雜湊核對），並將 `original_script` JSON 內經核驗的 `reviewLinks` 透過 `worker_input.py` 與 `pack.py` 帶入索引（不更動 `learning_content` 嚴格 Schema）。
  - `daily_podcast.py` 支援 `--history-dir`（排除前 7 日已使用的 `senseId`）；`run_daily_podcast_prompt.py` 每日複製前 7 日 `*.targets.json` 傳入離線容器去重。
  - Windows 每日自動排程 `ELP-Newsroom-DailyPodcast`（每日台北時間 `00:35`，接續 VPS `elp-newsroom-podcast-prompt.timer` 的 `00:20` 出題）：由 `tool/newsroom/run_windows_daily_podcast.py` 使用本機 ADC 呼叫 Vertex AI `gemini-3.8-flash`（雙階段生成＋獨立審稿，從 8 個既有 taxonomy 分類中動態擇一）、Google Cloud TTS `Chirp3-HD`（`Puck`/`Kore` 24kHz PCM WAV）、本機 FFmpeg、ELP Dart VM Learning Kit 驗證，並透過官方 Coordinator `bbc-pipeline-v1` 原創工作發布至平台共用目錄。
