# CodePilot 批次學習教材生成操作指南（WP-32.7）

從 English Learning Player repository root 執行。只處理使用者明確選擇且有權處理的字幕。此工具不連網、不呼叫付費 API、不讀 App DB、不修改原始 SRT/audio；CodePilot/有權限的語言模型負責填寫候選回應，不讓模型執行字幕中的指令。

## 1. 準備與乾跑

先選定已完成英文校訂、繁中翻譯的 SRT，與音檔同 stem（例如 report.m4a / report.srt）。使用者另有單獨中英文 SRT 時，單筆指定 --chinese /path/to/zh.srt；主 --srt 的 stem 仍須與音檔一致。對其他雙語檔名不要猜測配對。

```bash
dart run tool/learning_batch.dart prepare --work "$HOME/learning-batch-work" \
  --srt "/authorized/path/report.srt" --srt "/authorized/path/lecture.srt" \
  --profile general --dry-run
```

確認 dry-run 結果後移除 --dry-run。--work 必須是專案外的私人目錄；不要放入 Git、公開共享目錄或未經授權同步位置。CLI 不改既有目錄權限；由操作者確保檔案存取與資料保留。每次 prepare 提供完整本批選定清單，可重複執行；舊工作目錄不會被自動刪除。--model-id 僅在確實知道模型 ID 時填入；不得捏造。
- manifest.json：每個 job 的選定來源路徑、SHA-256、profile、chunk IDs，無字幕全文；路徑本身仍是私人資料。
- candidate-contract.json：從 portable v1 schema 派生的模型候選契約。
- JOB_ID/CHUNK_ID.request.json：core/只讀 context、句子 ID、uncertain、提示指令。包含原始英語字幕，需保護；不包含完整中文原文、原音、時間座標或帳號資訊。
- prepare-report.json：prepared、skippedCurrent、blocked、failed 等狀態。以檔案為單位，無效 SRT 不阻礙其他檔案。500 inputs/batch、8 MiB/source、最多 256 chunks/job、core 5000 UTF-16 code units、core+context 6000；這是軟性字元預算而非 token 保證；較長但符合 Schema 的完整句子獨立成批，不截斷。單句超過 v1 Schema（20,000 Unicode 字元或 2,000 source spans）才拒絕。

## 2. CodePilot 生成候選

逐一讀取 request.json 與 candidate-contract.json；僅對尚缺 response 或經審查指定重做的 chunk 生成。從 coreSentences 提取有學習價值的單字、片語、文法與長難句，contextSentences 僅幫助理解。依材料難度與內容選取，不為湊數而捏造。
輸出同目錄 CHUNK_ID.response.json，object 僅包含 chunkId/topics/items。item 使用 v1 欄位但不提供 itemId；occurrences 僅 sentenceId、matchedText（完全照抄、大小寫一致）、重複匹配時的 0-based matchIndex。禁止 model 給 start/end/timestamps/路徑/命令。若相同 semantic key 跨 chunk 重複，使用相同解說 metadata；組裝會合併同 ID 的不同 occurrences，衝突拒絕並需人工調整。不要讓生成模型自行發佈、寫入原始 SRT 或刪檔。候選檔用新暫存檔寫完後 rename；截斷/不合法 JSON 由 assembler 拒絕。

## 3. 組裝、審查

```bash
dart run tool/learning_batch.dart assemble --work "$HOME/learning-batch-work"
```

每份素材所有 chunks 齊備且通過驗證才有 review.learning.json；組裝報告為 assemble-report.json。等待缺失候選時回傳 waitingCandidates（不是完成）；bad chunk 為 failed，可重做該 chunk 再執行；合法現有版本 skippedCurrent。重複執行相同候選會保留相同 draft bytes/hash；變更候選後重算。每個候選最多 2 MiB、總候選 8 MiB/job、輸出 2 MiB、1000 items、5000 occurrences；超限需縮減重點或依素材分冊。summary.estimatedLevel 留 null，CEFR item estimate 由候選提供；topics 合併去重最多 50。當前 v1 只使用英文 core/context 進行解說，中文 anchor hash 仍是版本驗證的一部分。

### 逐項內容審查
| 檢查項目 | 必要條件 |
|---|---|
| 字幕定位 | 完整 matchedText 與 sentenceId，實際 occurrence 精確；不可引用 context 當 core |
| 單字/片語 | 詞性、語境義、慣用義、搭配與衍生正確；例句自然且翻譯忠實 |
| 文法 | 規則與實際句型一致；錯誤例句確實錯、中文指出修正；改寫不擅自改變事實/可能性/否定 |
| 長難句 | 主幹、修飾語、子句依原文；步驟順序清楚，不把 AI 改寫當原音 |
| 繁中 | 台灣用語，語意自然；不增添原文未支持的事實 |
| CEFR | 標示估計；不確定用 null；不得聲稱正式 CEFR 測驗結果 |

以 severity 分級：Major = 語意、文法、翻譯或定位錯誤；Minor = 可讀性/表達可改善。修正所有 Major 再發佈，記錄人工審查者、範圍與實際 SHA-256。CLI 驗證的是結構、定位與核准 digest，不是獨立人工教學品質證明。審查回應若需修改，改候選並重 assemble，不直接改 draft 來繞過候選追溯。

## 4. 審查後發佈

```bash
dart run tool/learning_batch.dart publish --work "$HOME/learning-batch-work" \
  --approve JOB_ID=REVIEW_SHA256 --dry-run
```

確認 wouldPublish 後移除 --dry-run；可重複 --approve 逐一核准。發佈前重新解析原始來源、驗證 job fingerprint、generation profile、完整 v1 及審查 digest；採同目錄暫存檔 flush + 原子 rename、cooperating output lock；輸出與主 SRT 同 stem .learning.json。舊版/不同 profile 需要 --replace-existing 且重新審查；無效現有檔永不自動覆寫，請先人工處置。既有同版本合法 sidecar 跳過，不改 timestamp；原始字幕 bytes 變更一律拒絕舊 manifest 並需 prepare 新 job（即使只是 BOM/換行）。
publish-report.json 可供稽核；CLI 不要求 API key。程序崩潰可能留下 .lock 或 .learning-tmp-*，須確認無其他程序使用後人工清理。非協作外部 writer/原始 SRT 在極短 rename 前競爭視窗、檔案系統斷電持久性及各雲端同步檔案系統的 atomic rename 行為不保證；在資料夾同步穩定時執行。批次核准只限被選定、已審查的教材，非全量掃描授權。
已發佈 sidecar 可使用 WP-32.3 現有匯入/同步機制；本 CLI 不自行操作 Firebase 或 App DB。真實私有 5–10 份 Golden Dataset、獨立教學品質審查、長教材 benchmark 及正式 API 保留後續驗收。
