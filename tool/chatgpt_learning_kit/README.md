# ChatGPT Learning Content Generation Kit v1
English Learning Player · WP-32.8.1

## 一般 ChatGPT 對話如何使用
在支援程式執行與檔案輸出的 ChatGPT 對話中上傳本 ZIP 及一份或多份已校訂的雙語 SRT。貼上 PROMPT.md 的提示詞（或要求讀取本檔與 SKILL.md 並照規範生成）。不需要上傳音訊、Flutter 專案、Firebase 或 API key。

先確認執行環境實際提供 Python 3.9+ 及 Node.js 18+（不需 pip/npm install）。本套件將 App 的純 Dart 原始碼編譯成 JavaScript；Python 只管理檔案、流程及審查 Hash，不重寫 parser/validator。**若執行環境沒有 Node.js 或不能執行附件，不得宣稱完成可匯入教材，也不要手算或猜測 Hash、座標。** 可在 Mac 本機以相同 ZIP 執行，或請 ChatGPT 只輸出候選 JSON，再用本套件組裝。普通對話不保證提供程式執行環境；本 ZIP 的 SKILL.md 是可讀的工作規範，並非自動安裝全帳號 Skill。

## CLI（解壓至 kit，工作、輸出、原始來源目錄分開）
```bash
python3 kit/learning_kit.py check
python3 kit/learning_kit.py prepare --work ./work --srt ./sources/article.srt
# 多份：重複 --srt；最多 100 份。分開中英軌：單筆加 --chinese ./sources/article.zh.srt。
# 讀取 work/<jobId>/<chunkId>.request.json 和 candidate-contract.json，
# 生成同 job/chunk 的 .response.json；不產生 itemId、start/end、時間、Hash。
python3 kit/learning_kit.py assemble --work ./work
# 查看 readyForReview 報告、review-<sha256>.learning.json，逐項實質審查後：
python3 kit/learning_kit.py publish --work ./work --out ./deliverables --approve JOB_ID=SHA256 --dry-run
python3 kit/learning_kit.py publish --work ./work --out ./deliverables --approve JOB_ID=SHA256
python3 kit/learning_kit.py validate --srt ./sources/article.srt --document ./deliverables/article.learning.json
```

assemble 遇到缺少候選為 waitingCandidates，非完成；針對缺失／錯誤 chunk 補齊重跑。同 plan 相同候選得到相同 draft/digest；修訂內容產生新 digest，不刪除舊 draft。每個 chunk core 5000 UTF-16 units、含 context 至 6000，最多 256 chunks；單句過長不截斷。8 MiB/source，2 MiB/candidate/成品，8 MiB aggregate candidates，1000 items/5000 occurrences。計算 UTF-16 而非 Unicode scalar offsets。分開中英 SRT 必須明確提供，不猜測；雙語合併 SRT 不另帶中文軌。以原始 bytes 作 provenance；BOM/換行變化也需新 plan。

publish 只輸出另選資料夾中的同名 .learning.json，使用核准之確切 SHA-256，重跑同內容不覆寫；不同內容存在則拒絕，改選新輸出資料夾。硬連結原子建立需檔案系統支援（例如一般 APFS、ext4）；不支援則報錯，不退回破壞性寫入。沒有執行正式 App DB、Firebase 或網路行為。不同檔案 basename 忽略大小寫衝突、相同來源內容且 profile 相同的 job 重複均拒絕，分批處理即可。工作目錄含原文與檔案路徑，勿共享或提交 Git。核准僅表示操作者審查，不是獨立人工認證。上傳資料需有權限。

## 匯入
把 deliverables 下的 article.learning.json 放到 article.m4a / article.srt 同資料夾，再透過既有 Folder Import 或 App 匯入。請勿改字幕內容或將教材配給另一份 SRT；App 會再次校驗來源。若 SRT 已校訂後變更，重新生成；不靠手改 JSON 修補定位。App Schema v1 不變，與 WP-32.1～32.8 相容。

## 文件
- SKILL.md：ChatGPT 工作流程與品質規範
- PROMPT.md：貼到一般對話即可啟動
- learning-v1.schema.json / candidate-contract.json：由同一 App validator 派生
- engine.compiled.js / engine.cjs / learning_kit.py：本機 offline deterministic 工具
- examples/batch_samples.json：合成新聞、講座與辯論的候選示例；非真實私人教材。
- BUILD-MANIFEST.json：版本、來源檔 SHA-256、分發檔 SHA-256。
