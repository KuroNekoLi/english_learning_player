# ELP Newsroom 自動出刊操作手冊

現行多期預覽請先讀 [每日出刊與驗收](DAILY.md)。以下保留單批驗證與比對指令。

版本 1.0　｜　2026-12-18　｜　Codex、Muse、Gemini 與其他執行者共用

從這份文件開始。依序讀 [品質與盲聽複核](QUALITY.md)、[VPS 接入規格](VPS.md)、[可交給不同模型的工作指令](AGENTS-PROMPTS.md)。任何執行者都可從零開始，不必取得先前聊天。若文件和執行中的契約不同，先保留輸入、版本與差異，依實際上游契約重新驗證。

## 1. 成品與界線

使用者打開首頁應能立即聽一小段真實原音、作答、看到證據，接著對聽另一則報導、查看上下文或存入複習。要換題材，只改來源清單。驗收時禁止改 Dart、補寫單篇答案、為特定 ID 選版型，或把手編文案放進自動驗收的輸入。

| 路線 | 交給流程的東西 | 流程產出 | 本次證據 |
|---|---|---|---|
| 新聞 | 一行一個 YouTube 連結，以及主機已產出的對應 M4A、雙語 SRT、Learning Kit | 選題、同詞對照、真實來源封面、導讀、片段、題幹、干擾項、解說與查句提示 | 十支候選選了八支。程式未讀取手編的 issue.json |
| 原創 | 已核可資料夾裡的 media.m4a 與 content.srt | 首句標題、雙語導讀、音波圖、數字或大意題、逐句音訊 | Peru studies Antarctica 的本機歷史產物，八段。這次沒呼叫付費 TTS |
| 換批 | 程式從候選移除前一期焦點兩支，保留其餘 | 重選另一個主題與五篇內容 | 相同 Flutter Web build，兩次使用不同內容包 |
| 只有 SRT | 前端「匯入字幕」 | 雙語閱讀、填空、查句與收藏 | 不提供原音，不通過新聞音訊出刊檢查 |

本版實作的是既有教材產物之後的自動編排與本機預覽。新網址缺少對應檔案時會列為未就緒，不能憑網址就下載、轉錄或捏造內容。如何接上真正的採集、辨識、翻譯與 Gemini 路線，見 VPS.md。正式後端不需要啟動這台 Windows 主機的預覽伺服器。

## 2. 哪個檔案負責什麼

| 檔案 | 責任與禁止事項 |
|---|---|
| links.txt | 十個實測來源。只允許網址，不混入標題、題目、手動排序分數或解說 |
| sources.py | 驗 YouTube ID、找唯一三件組、讀取 oEmbed 和同 ID 縮圖、解析時碼、核對學習檔與字幕 |
| compose.py | 選完整句、算雙語重疊、決定配對與主文、出題、排序、擷取原創輸入。自動版唯一編排入口 |
| pack.py | 按原句找唯一位置、確認雜湊、生成音檔、封面、feed、manifest、切換 CURRENT。單獨執行預設是手編對照組，不能代替 compose.py |
| reissue.py | 消融測試。自動移除第一期主題影片，從其餘影片重跑 |
| check_issue.py | 重讀發布包，逐題還原答案，逐檔驗完整性與 WAV 長度。可單獨呼叫 check(folder) |
| review_gate.py | 產出盲聽卷、複核請求、回填模板，核對回傳證據。沒有任何雲端發布權 |
| preview.py、run_local.py | Flutter Web 編譯與本機預覽。伺服器只提供索引列出的公開媒體、期刊內容與 App 檔案 |
| ../../lib/main.dart | 正式與本機共用的 Flutter 入口。preview.py 選用 Worker 的出刊資料。每日三句在 daily_page.dart 依台北出刊日挑選 |
| issue.json | 早期手編版，只供比較。移除或更改它不應改變自動版結果 |

## 3. 本機快速重現

工作目錄為本專案 elp。Windows 上層資料夾附 Open-ELP-Auto.cmd、Open-ELP-Alternate.cmd、Make-ELP-Issue.cmd。前兩個開啟已驗證版本，第三個重建。預覽期間保留伺服器視窗。若來源已搬走，先檢查路徑，不能把缺少的檔案換成其他影片。

目前主機使用 Python 3.12、Flutter 3.50.1、已準備好的 Flutter 相依套件與 FFmpeg。Python 產線只用標準函式庫。FFmpeg 須支援 AAC 解碼、PCM、showwavespic 與 PNG。先在 elp 根目錄執行下列 PowerShell。

```powershell
$env:Path="$HOME/develop/flutter-3.50.1-elp/bin;"+$env:Path
$env:FFMPEG="$HOME/.codepilot-mcp/bbc-tools/bin/ffmpeg.exe"
$original="$HOME/Documents/Codex/2026-12-16/VPS-Original-Factory/peru-evidence"
python --version
flutter --version
& $env:FFMPEG -version
python -B -m unittest discover -s tool/newsroom -p "test_*.py"
flutter analyze --no-pub
flutter test --no-pub test/listening_edition test/news
python -B tool/newsroom/preview.py --build
```

缺套件先依專案鎖檔恢復，相依快取已齊時可用 flutter pub get --offline。確認上一步退出碼為零才往下。不需 Firebase、Google 登入、Gemini 金鑰、SSH 或系統管理員。

### 重建兩期

```powershell
python -B -X utf8 tool/newsroom/reissue.py --links tool/newsroom/links.txt --original "$original" --fetch
python -B -X utf8 tool/newsroom/check_issue.py
python -B -X utf8 tool/newsroom/review_gate.py --folder build/newsroom/automatic
python -B -X utf8 tool/newsroom/review_gate.py --folder build/newsroom/alternate
```

--fetch 僅以公開影片 ID 查 YouTube oEmbed 與原縮圖。已快取時省略即可。未帶 --original 就跑新聞版。review_gate.py 沒收到完整審查時回傳 2 和 HOLD，這是正確的拒絕結果。只在確認上面檢查通過後開本機預覽。正式發布仍須另驗。

```powershell
python -B tool/newsroom/run_local.py --edition automatic
python -B tool/newsroom/run_local.py --edition alternate
```

各在一個視窗執行。預設埠 48131 與 48132。若舊版仍在服務，新程序會找其他本機埠，以新視窗顯示網址為準。多期預覽以 DAILY.json 為準，單期目錄沿用 CURRENT。在首頁按更新可讀取更新後的索引。要復現空輸出測試，指定全新目錄 `--root build/newsroom/replay` 分別給 reissue.py 和 check_issue.py。來源、縮圖快取、版本與 FFmpeg 相同時對照兩份 comparison.json。

### 換自己的輸入，完全不改前端

1. 在工作區外準備一個獨立目錄，只放已獲准的媒體與教材。例為 inbox/job-001/topic [VIDEO_ID].m4a、inbox/job-001/report.srt、inbox/job-001/report.learning.json。VIDEO_ID 必須是實際 11 碼。每一子目錄只放一個來源，避免錯配。正式系統應按已簽收的 artifact ID 取檔，不能信任檔名。
2. 把已完成上游工作的網址寫入 UTF-8 清單，每行一支，用 https 的 youtube.com/watch?v= 或 youtu.be/ 格式。短網址時間參數不改教材起點。清單會去重並按 ID 排序。無效網址會中止整批；找不到本機檔的有效網址會留下跳過原因。
3. 在新輸出位置編排。不可對正式教材目錄下寫入選題及音訊切片。每個輸出目錄只允許一個生成程序。

```powershell
python -B -X utf8 tool/newsroom/compose.py --links links-new.txt --artifacts inbox --output build/newsroom/trial --limit 8 --fetch
python -B -X utf8 tool/newsroom/review_gate.py --folder build/newsroom/trial
python -B -X utf8 tool/newsroom/preview.py --output build/newsroom/trial --port 48140 --open
```

4. 只想自動掃描時，省略 --links。會從指定目錄枚舉具學習檔與音訊的候選，略過驗證副本，限四分鐘以內的短篇。指定清單不套用四分鐘上限。若候選只有一支，允許單篇聽讀，不應硬湊跨篇或每日三句。
5. 分別檢查 selection.json、generated.json、CURRENT 與同版本 manifest.json。若任一版本號不同，先停止再隔離該次輸出。沒有合格影片時保留舊版，不可把舊版說成本期成功。

## 4. 實際編排演算法

1. 解析連結後只保留影片 ID。核對來源音檔、字幕與教學檔。SRT 原始位元組須吻合 kit.source.originalBytesHash。驗證 sourceSpans 的 cueOrdinal、rawStartMs、rawEndMs。忽略 uncertain 的教學標註，僅採用能在對應英文行找到的 matchedText。這些檢查不取代上游原生驗證。
2. 以 UTF-8 讀雙語字幕。候選要求英文大寫開頭、句末有標點、中文亦完整、有唯一原句、1.1 至 12 秒，排除中括號、概述、辨識存疑與斷句標記。至少有三個不同中文候選。原始字幕仍完整保留。在預覽中這是篩選規則，無法保證所有保留句子都完整。
3. 每句有教學重點加 4 分，重點含空格加 2 分，2.6 至 8.3 秒加 1 分，中文不超過 35 字加 1 分。相同分數先取較早的原句。首選教學詞以二至四詞的常用搭配為先。
4. 建立跨篇英文單詞與雙詞索引，排除高頻虛詞。至少兩則不同來源有相同英文鍵、不同句子、不同翻譯，且繁中有 2 至 7 個相同連續漢字。單詞須有學習標註且至少六字母。索引超過 60 筆不配對。排名採學習標註 14 分、雙詞 5 分、兩句原分數、中文交集長度加權、主題相符 4 分。完整公式以 find_pair 為準。這只能證明字面交集，不能推論兩篇講同一事件。
5. 用排名第一組製作封面與對聽。若共有詞後是簡短述語，擷取原文中的述語片段作對照。其他情況標出共有詞。沒有可信交集就撤下配對入口。其餘篇目依句分數和片長排序。一般新聞標題沿用來源標題，中文導讀來自 kit 主題與關鍵詞。原片縮圖依同 ID 嘗試 maxresdefault、hqdefault，缺圖顯示文字。不得以相近新聞的圖片代替。
6. 出題按下列順序嘗試。第一種，重點是單字且 kit 有詞性、能找到同詞性不同字，將原句該詞遮住一次，加入兩個同篇干擾詞。第二種，有單一兩至三位數及後接單位時，產生數字辨識題，錯誤數字只允許作答選項。第三種，以該句真實中譯為正解，從同篇選兩個長度接近、字面差異足夠的其他中譯。答案順序由內容雜湊決定。仍有雙解或錯譯須退回，不能只因有三個選項就採用。
7. 每個題目保留 anchor、focus、cue、options、answer、why。從完整字幕重新定位唯一 anchor，focus 必須是其子字串。零匹配或多匹配都退件。預覽不靠預先指定第幾秒，也不修改原稿配合題目。
8. 原創分支只取核准的兩個檔案。首個合格句提供標題與中文，優先取含數字的句子出題。FFmpeg 用實際音訊產生波形。未提供觀點或來源證據時，不補寫人物、照片、新聞日期或程度。多節目與正式標題的擴充見 VPS.md。
9. 每次解碼一個來源後按原始毫秒區間切 24 kHz、單聲道、16-bit WAV。音訊超界超過 200ms、空片段或解碼期間音檔改變即中止。前端使用相同 article ID 和零起算 cue。每日三句由前端依當地曆日從不同篇目輪選三句，優先有解說的完整句。缺三句時整列隱藏。
10. 每篇 ID 由來源鍵及字幕雜湊衍生，字幕換版可能建立新 ID，所以正式遷移必須保留 material ID 與舊收藏對照。所有檔案先寫暫存目錄，再核對清單與雜湊，最後原子切換本機 CURRENT。這個指標只代表預覽，不代表正式簽收。

## 5. 哪些輸出值得先看

- build/newsroom/comparison.json 列出兩期版本、實際移除的影片與主題。
- 每期 selection.json 列出入選、跳過原因、主文、配對句及題型。generated.json 是完整可重製的編排結果，不是下次生成的輸入。
- 每期 CURRENT 指向不可變目錄，內含 manifest.json、assets/news.json、edition/。manifest 保存來源原標題、網址、媒體與字幕及 kit 雜湊、題目位置、圖片來源、各輸出檔雜湊。它不是簽章。
- 每期 blind-版本.json、review-request-版本.json、review-template-版本.json 依序給盲聽者、複核者、填表人。放在預覽服務之外。
- 失敗先留記錄。禁止覆寫舊教材、刪除別人的產物，或把未驗證的回填資料加入發布流程。
