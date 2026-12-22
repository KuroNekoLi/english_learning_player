# Newsroom 接手實作交接

## 原創節目相容路徑

當 Muse 等工具在 bbc-pipeline-v1 發行原創節目時，來源 checkpoint.source_type 必須為 original。用完整 script_sha256 核對 job_key 與 orig_ 加前十六碼的 material_id，確認 rights 中有原創稿和語音授權，再驗證已發布的原生、字幕審核及音檔解碼紀錄。原始合成音檔可能經重新編碼。以同一工作中獲准發布的音訊及字幕摘要和原稿版本為依據，禁止用首次 TTS 的檔案替換實際發行音檔。缺證時保留隔離狀態，不得當作 YouTube 或杜撰來源 ID。統一版 original-content-v1 仍使用原本的 content_identity。


2026-12-20 更新。請先讀 [多期出刊與主機驗收](DAILY.md)。Worker 現在直接累積 DAILY.json，每批可傳 --issued-at 指定含時區的出刊時間。以下是早期單批驗證紀錄。

2026-12-18。主機已接通「有驗證紀錄的素材 → 自動選題及出刊 → ELP 播放」。獨立試聽、授權、VPS 端匯出掛接與正式發布仍待驗收。部署版本是透過唯讀的 Windows CodePilot 狀態取得，確認為 `3ecd5a311d02862f1febaed3589ceea069e6e886`。

## 試用與重建

- [開啟本機 Worker 版](http://127.0.0.1:48136/)。工作區根目錄的 Open-ELP-Worker.cmd 可重開。請以本機帳號在私人環境操作。
- 選首頁的聽力挑戰，看答案及字幕，接著聽對照的另一篇。
- 已在本機從三份既有通過 Dart VM 檢查的 CodePilot 素材自動編排。版本 e43bccfbe21cf141b548，三篇、71 段音訊。這次使用歷史音訊檔與具名驗證紀錄，在預覽階段重做組稿。
- 工作區 audit-v4/native-export 含使用者本機真實教材，不放入 Git 或交接壓縮檔。建置輸出位於 elp/build/newsroom/worker。先讀 [操作手冊](RUNBOOK.md)、[品質規則](QUALITY.md)。首次使用 Flutter build 請依 RUNBOOK 準備 SDK 和套件。

從 elp 根目錄執行。請使用新的匯出目的地。下列是此次有真實驗證紀錄的三件組，非每個素材資料夾都能通過。

```powershell
$evidenceRoot = Join-Path $HOME '.codepilot-mcp/bbc-artifacts'
$exportDir = '../audit-v4/replay-export'
$batchPin = python -B -X utf8 tool/newsroom/export_local_evidence.py --output $exportDir --source "$evidenceRoot/dot-batch-NMHXDRtTRoM" --source "$evidenceRoot/dot-batch1812-tu17rtrsUdg" --source "$evidenceRoot/dot-20261218-bailey"
if ($LASTEXITCODE -ne 0) { throw 'Export failed' }
python -B -X utf8 tool/newsroom/worker.py --worker-batch "$exportDir/batch.json" --batch-sha256 $batchPin --output build/newsroom/worker
if ($LASTEXITCODE -ne 0) { throw 'Issue rejected' }
python -B tool/newsroom/preview.py --output build/newsroom/worker --port 48136 --open
```

本機匯出器依 native_validation.json 與 local_publication.json 的雜湊定位檔案，遇到歧義、不符或缺件即停止。匯出工具產生的 local- 素材識別只代表此測試輸入。正式素材 ID 由權威服務提供。

## Worker 輸入與原子切換

1. `worker_input.py` 讀取 `elp.newsroom-worker-batch/1`，scope 固定為 local-preview。呼叫端同時提供上游實際交付的索引 SHA-256，避免單換索引即可修改內容。索引每篇帶來源類型、ID、標題、頻道、引用網址、素材/發行 ID、三件組的相對路徑、大小、SHA-256 及 nativeValidation。只接受目錄內符合大小與類型限制的實體檔案。
2. 素材原生驗證須為 ELP Dart VM PASSED，驗證教材與字幕的雜湊，若回條包含媒體也核對信任鏈。對僅驗文本的回條，匯出控制端仍必須提供經權威資料綁定的 media hash。程式拒絕純 portable-kit-fixture 回條。雜湊驗證不是審閱身份或授權的證明。
3. `worker.py` 沿用 compose、pack、check_issue、review_gate。執行時不走舊的素材目錄掃描。內容包攜帶版本、來源及批次雜湊，私有 worker 子目錄留選題與審查資料。播放器只提供現有的 feed、音訊、圖片及 web 應用，不服務盲測結果或上游紀錄。
4. 編排與檢查在獨立暫存目錄進行，所有步驟通過才切換最外層 CURRENT。篩出的每筆題目與全部 WAV 再檢查一次後才生複核包。相同版本可重跑並沿用，損壞的輸入不會取代原本可用版本。狀態固定 HOLD，供本機試用與複核。
5. 原創使用同樣的三件組並產生波形。受控 RSS 或直連資料可用 sourceKind authentic，要求無私密參數的 HTTPS 原始引用。來源轉成語系字幕、Learning Kit 與原生回條仍由 CodePilot 上游處理。原創及非 YouTube 的匯出契約用合成測試驗證，沒有將該測試當作真實服務驗收。

## Coordinator 接入

`export_coordinator.py` 提供接收端，依部署版 `src/coordinator/server.ts` 的 Publisher work package 欄位與 `src/coordinator/store.ts` 的來源及 native evidence 綁定實作。這段可在隔離工作環境先驗證。現行 Coordinator 的 `GET /jobs/{jobId}/artifacts`、`quality-receipts` 及媒體讀取都受租約限制。它們不適合另啟一個只為讀取資料而搶租約的服務。

1. 在現有**已授權**的 CodePilot Worker 讀取路徑內，或其後接的獨立私有佇列，擷取當下允許交付的結果。需一份物件含 workPackage。對 BBC v3，另有 nativeReceipt，須為 quality 回條指向的 NATIVE_VALIDATION 紀錄。不要以歷史 job id 假裝取得現行租約，也不要以簡單的 status 作為可出版教材的依據。
2. 將每個 capture 的雜湊交給受權接收端。媒體、雙語稿、Learning Kit 各自以完整 SHA-256 為檔名放進受控 blob 目錄。採經驗證的公司內交付機制，避免匯出 token、帳號資料或其他使用者工作。設定 ELP_NEWSROOM_OWNER 為該工作實際授權的單一帳號。不同帳號不得併在同一次輸出。接收端目前只接受私人來源。
3. 使用 `python -B tool/newsroom/export_coordinator.py --capture snapshot.json SNAPSHOT_SHA --blobs BLOB_DIR --output NEW_DIR`。每個 capture 重複指定一次。CLI 回傳 batch SHA。務必從可信交接紀錄取 SNAPSHOT_SHA。JSON 裡的權限欄位不足以讓任意來源得到信任。worker.py 只接受上一步的 batch SHA 及 NEW_DIR/batch.json。
4. 存下本機版本與品質證據。執行 `review_gate.py --folder OUTPUT` 可從 CURRENT 重新產生複核請求，缺獨立證據時會返回 HOLD。保留 worksheet 中的盲聽、翻譯、選項及相關權利核對。現有工具不簽發允許公開的回條。
5. 上線前用受權 Linux staging Worker 接上真實 capture 產生點，驗一次全新新聞、一次原創，以及一份非 YouTube 媒體。測錯帳號、錯 SHA、來源撤回與重試。將正式發行資產接到現有受信任發布流程。上線版媒體儲存優先沿用不可變 M4A 加起訖時間，現在的逐句 WAV 用於保持現有預覽播放器相容。

## 實測證據

| 驗收 | 結果 |
|---|---|
| VPS 唯讀狀態 | 健康、ready，未調整設定 |
| 23 個 Python 測試 | 通過。含跨帳號拒收、回條竄改、檔案越界、重複來源及來源綁定 |
| Flutter analyzer 及 Newsroom/Listening 16 個測試 | 通過 |
| 歷史兩期 | 重驗 356 段與原版本一致 |
| Worker 真料 | 現有三份原生證據、71 段，重跑版本一致 |
| 負例 | 變更字幕一個 byte 即拒收，CURRENT 保持可用版本 |
| Chrome | 真實音訊已開始並推進、作答成功，私有證據路徑為 404。進行自動驗證時採靜音 |
| 尚待驗證 | 實際 Coordinator capture、Linux Worker、獨立聽感及可發布權利 |

VPS 與 Firebase 維持原有執行狀態。這次沒有部署、更新付費服務、呼叫 TTS、重新做 ASR、提交 Git 或推送。CodePilot 已核對來源檔案，現有工具不提供跨租約擷取完整素材快照的功能。下一步是在有核准的隔離環境掛接匯出點與跑三條真實來源路徑，並完成獨立品質與使用權驗收。
