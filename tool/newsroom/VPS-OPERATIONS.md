# VPS 每日教材與清理操作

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
