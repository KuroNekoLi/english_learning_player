# 每日教材出刊與 App 驗收手冊

2026-12-20　適用於 Codex、Muse、Gemini 與人工編輯。實作入口是 lib/main.dart。共用教材會進入首頁，管理功能收在「我的」。沒有獨立的選讀頁。

## 先弄清楚資料來自哪裡

| 路徑 | 現在能做的事 | 更新方式 |
|---|---|---|
| 一般 App | 讀取目前帳號已同步的正式目錄資料。平台教材和相容的舊新聞頻道可直接上首頁，點播放時交給原播放器。 | 沿用正式同步與存取規則。缺少圖片時用頻道排版，有本機中英字幕時加上逐句閱讀和填空。 |
| 私人 Web 驗收 | 同一個 App 讀取主機上已檢查的多期教材，含封面、整段原音、逐句聽力題、每日三句、對聽和查句。 | Worker 寫入同一個輸出目錄，首頁更新即可看到新一期，無須重建。 |
| 私人 Android Debug | 相同程式打入某次已驗證的索引、圖片、完整 M4A 和練習 WAV，可離線測試這批內容。 | 是建置當時的快照。更新內附期刊要再建一次。 |
| 正式雲端增強版 | VPS 每 15 分鐘檢查共用教材，正式帳號由 readSharedNewsroom 讀取近三日與往期。| [現行出刊、回補與故障處理](VPS-OPERATIONS.md)。|

預設 assets/newsroom/current.json 是空陣列。沒有登入、目錄或本機期刊時，首頁引導登入或匯入。正式安裝不能從打包在別台主機上的私人輸出自動取資料。私人驗收包的所有教材對拿到包的人都可見，絕不可當作帳號權限機制。

## 執行前的交付條件

1. 請先讀 [WORKER.md](WORKER.md)、[QUALITY.md](QUALITY.md) 和 [VPS.md](VPS.md)。記錄來源權限、來源 ID、發布者、原始標題、可追溯網址、教材 ID、上游版本和含時區的實際出刊時間。演練歷史資料需記錄時間依據，不把處理時間冒充新聞發生時間。
2. 只拿到網址時，請交由既有授權的上游執行下載或接收媒體、語音辨識、切句、雙語字幕與 Learning Kit 製作。節目則用定稿腳本與實際合成音訊重新對齊。檢查人名、數字、否定、轉折、問答者與時間軸。用原生驗證器對最終檔案做驗證。Newsroom Worker 本身不提供 ASR、TTS、授權或翻譯。
3. 標準輸入是 worker_input.py 的 elp.newsroom-worker-batch/1，scope 固定 local-preview。每批 1 至 20 份，禁止重複 materialId 或來源。youtube 的網址必須對應影片 ID，authentic 要有乾淨的 HTTPS 引用網址，original 不帶來源網址。每筆帶 media、subtitle、learning_content 的相對路徑、大小和 SHA-256。M4A 不超過 200 MiB，雙語 SRT 與 Kit 各不超過 2 MiB。nativeValidation 必須和同一組輸入綁定。不得自填 PASSED 或把同名素材當作同一版本。
4. 已授權的 Coordinator 匯出依 WORKER.md 的 capture 程序。舊版已驗證的本機 YouTube 資料夾可用下列轉接器。只有影片 ID 的檔名必須能從相符的中繼資料取得原標題。轉接器產生的 local- 開頭 ID 僅供回放，正式串接務必用上游原有的 materialId。禁止混用不同帳號的私人批次。

## 主機重建

從 Flutter 專案根目錄執行，使用 Python 3.12、對應 pubspec.lock 的 Flutter 及支援 AAC 編解碼、PCM、PNG 和 showwavespic 的 FFmpeg。以下路徑替換成已授權的私人目錄。每次匯出使用新目錄，所有期刊共用同一個 releases 目錄。

```powershell
$root = Join-Path $HOME 'ELP-private'
$out = Join-Path $root 'releases'
$cache = Join-Path $root 'cache'
$batch = Join-Path $root 'batch-001'
$source = Join-Path $root 'verified-source'
$env:FFMPEG = Join-Path $HOME '.codepilot-mcp/bbc-tools/bin/ffmpeg.exe'
flutter pub get
$pin = python -B tool/newsroom/export_local_evidence.py --source $source --metadata $cache --output $batch
if ($LASTEXITCODE) { throw 'Stop at export' }
$when = [DateTimeOffset]::Now.ToString('o')
python -B tool/newsroom/worker.py --worker-batch "$batch/batch.json" --batch-sha256 $pin --cache $cache --output $out --issued-at $when
if ($LASTEXITCODE) { throw 'Inspect validation or editorial errors' }
python -B tool/newsroom/preview.py --build --debug
python -B tool/newsroom/preview.py --output $out --port 48158 --open
```

多筆素材重複傳入 --source。若已有標準批次，略過匯出，以受信任交付方提供的 pin 和批次取代範例。--metadata 僅用於已存在的同影片快取。當來源檔名本身足以辨識且無此快取，可省略該選項。Worker 的 --fetch 僅在允許網路取同影片縮圖時使用。缺圖不允許找不相關影片代替。驗收頁只綁定 127.0.0.1，不要把預覽伺服器開到網際網路。

```powershell
# 下次出刊時，在另一個視窗以新批次重跑 worker.py，沿用 $out。
# 若已存在獨立 pack 產物，將已驗證的版本加入每日索引。
python -B tool/newsroom/daily.py --output $out --revision $revision --issued-at $when
# 僅限私人 Android 驗收。路徑需在專案外且尚不存在。
python -B tool/newsroom/private_build.py --output $out --apk "$root/ELP-private-debug.apk"
```

revision 是 manifest.json 的 SHA-256 前 20 位。手動收錄只能用同一個輸出根目錄下的完整版本。手編 pack 或 Podcast 獨立回放必須另註來源，不納入全自動 Worker 成功率。一般建置指令不會包含這批私有內容。

## 完整聽讀音軌

Worker 從同一份已驗證的原音產生完整的 AAC M4A 和聽力題的 WAV。完整音軌保留原始時間軸和自然停頓，索引的 `recording` 指向 `<article_id>-<音檔 SHA-256 前 16 位>.m4a`。檔案由期刊 manifest 驗證，先和其他受保護媒體一起上傳，再發布索引。Debug 入口用同一個通關機制授權 M4A，並支援位元組範圍請求。

登入後的共用教材沿用既有雲端原音。私人 Debug 期刊使用自己的完整音軌。只有練習 WAV 的舊期刊可閱讀和做題，重建並補齊完整檔案後才能在精讀頁播放。

## 編排與品質判定

1. **來源與封面**　匯入時以音檔、字幕、Kit 的原始位元組核對雜湊。影片只使用已驗證對應的縮圖，原創節目可從實際音訊繪製波形。保留原始標題，對照篇也不改成只有關鍵字的標題。
2. **可出題句**　依 compose.analyse 檢查 1.1–12 秒、英文 12–148 字元、中文 5–66 字元及完整句末標點。排除不確定標記、重複錨點和相似選項。至少三句不同完整譯文才出題。若素材不合格，保留共用目錄原始可播放項目，紀錄原因，禁止補造字幕、題目或原音。整批皆不合格就停止本批，保留前一期。
3. **焦點與摘要**　單篇先比對標題中的實詞，再看原句教學價值和長度。摘要優先引另一句相關、完整的繁中譯文，明確標「原文節選」。沒有可靠摘句或標題含否定時，改為聽力提示。這是保守的摘錄，不能當成整篇新聞的事實結論。盲審仍須看前後文、引述人和立場，尤其是跨主題訪談。
4. **練習**　填空答案還原後必須與原句吻合，選項取自合格素材。語意題選用同篇實際譯文。核對唯一答案、選項是否洩題、片段是否切頭尾。跨篇須同批兩則不同來源都有英文詞組和中文語意證據。若只有共用詞，不宣稱兩則是同一事件。來源因新版去重而少一篇就撤下對聽。
5. **版本**　Worker 先在暫存目錄核驗、編排、產生完整 M4A 與練習 WAV、生成複核要求，再發行不可變版本。DAILY.json 是多期預覽索引，寫入時排他鎖定、驗證所有版本、原子替換。CURRENT 是單批相容指標，最後更新。這兩個檔案沒有跨檔交易保證。重跑同版本不改原日期，同教材多版只顯示最新一份。索引壞掉時不要手改 manifest 或新建空索引覆蓋舊版，從上次已驗證的索引復原。異常中斷先確認沒有寫入程序，再由管理者判斷殘留 .daily.lock。
6. **App**　以台北日期分期，先顯示有內容的最近一期，每日精選和持續上架並列。往期只看選定日期。每日三句先跨篇，再從同日補足，湊不滿就隱藏。首頁只查目錄和本機可用字幕，不對每篇下載原音。已備齊的期刊會一次取得索引和逐句文字，完整精讀才載入單一音軌，獨立的聽力練習才取 WAV。首頁可手動更新、回到前景更新，停留前景每 15 分鐘再查。雲端更新尊重既有的過期檢查。私人裝置匯入不加入共用新聞。
7. **複核與出刊**　逐篇交付 materialId、來源、版本、音訊雜湊、題目時間、正解依據、圖像來源、排除清單及盲聽表。依 QUALITY.md 檢查原音、繁中、教學和授權。任何一項缺失保留 HOLD。通過自動檢查只代表可在主機試用。

## 驗收與正式接入

- 先跑 python -B -m unittest discover -s tool/newsroom、flutter analyze --no-pub 和 flutter test --no-pub test/news test/features/library/adaptive_app_shell_test.dart。用瀏覽器開啟兩批不同日期的實際內容，驗證點開前無媒體請求，完整精讀跨過至少三次字幕交界期間只啟動一個音軌，沒有暫停、換檔或重新啟動，答題可回原句，往期、查句、收藏與 Podcast 可用。故意破壞**拷貝**的索引，確認畫面保留舊期。不可修改正式資料做負例測試。
- 正式讀取由 readSharedNewsroom 查驗刊期、音檔、字幕及刪除標記。點封面或標題開啟同一播放器。點聽前導讀可以從重點原音進入，原句填空及一句挑戰仍使用短音檔。
- 正式發行需經獨立驗收，先上傳不可變媒體與逐篇內容，再切換有權限檢查、可回滾的分頁索引。以 materialId 接回原播放器，檢查 audioSha256 和字幕雜湊。避免把完整歷史字幕和所有 WAV 一次交給 App。正式行動版改用受權網路來源與按需快取，不沿用私人打包方式。接通前保留原目錄、下載、同步和無增強版播放。
- 「我的教材」是個人空間，「共用雲端教材」是共享目錄。私人資料按實際登入 UID 隔離，既有代理唯讀帳號只能看共用及自己的教材。
