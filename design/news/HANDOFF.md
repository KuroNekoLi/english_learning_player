# ELP Newsroom 第二版交接

> 以下是早期原型的歷史紀錄。2026-12-19 起以 [Newsroom 使用說明](../../tool/newsroom/README.md) 為準。

2026-12-18 · 本機 Flutter Web 原型 · design/elp-listening-edition

## 先試這三件事

在工作區雙擊 Open-ELP-News.cmd，或開啟 http://127.0.0.1:48128/ 。若開啟新的伺服器視窗，試用時請保留。第一版 Open-ELP.cmd 仍可單獨使用。

1. 在「跨篇查句」搜尋 when it comes to，比較 AI、智慧眼鏡和遊戲三篇的用法。點進原文看上下句，再收藏一句。
2. 在「匯入字幕」選擇工作區的 demo-captions.srt。這是沒有音檔的自製範例。切換中英顯示、做「原句填空」，重新整理後在「我的複習」揭曉答案。已掌握的句子隔天再出現，以裝置當地日期為準。
3. 回新聞封面，聽 24 秒猜重點，再比較兩則 AI 報導裡的 evade control 和 rein in。切到 Podcast 試聽睡眠專題，回新聞接著聽。

## 教材邊界

- 純雙語 SRT 已能做逐句閱讀、遮譯、跨篇搜尋、原句填空、收藏及複習。匯入 UTF-8 雙語 SRT，單檔上限 1 MB。匯入與學習狀態存在目前瀏覽器，清除網站資料會移除，沒有雲端同步。原句填空由本機從字幕抽詞，最多三題，短稿可能不足。
- 本機從使用者目錄 .codepilot-mcp/bbc-artifacts 讀取六份既有 YouTube 新聞字幕，共 421 段。另讀取 Downloads 的 Why_Your_Brain_Fights_Sleep.srt 及同名 m4a 作為 Podcast 範例。未確認此集由 Gemini 製作。可匯入 Gemini 產製的雙語字幕，尚未串接 Gemini 或 YouTube 自動抓取。
- 只有對應 m4a 和本機 .codepilot-mcp/bbc-tools/bin/ffmpeg.exe 都存在才可提供原音。伺服器依核准曲目和字幕區間即時擷取片段。沒有聲音時請走文字練習。部分詞語說明取自已有的 .learning.json。首頁選題、插畫、理解題和對照句為本次編排，並非單靠 SRT 自動生成，也不是即時新聞。
- 下一步建議先用字幕庫中重複出現的片語組成每日三句，保留來源與上下文。再把有相同主題的 Gemini 節目作為延伸聽力。用隔日複習率與新語境答對率驗證效果。

## 程式與重建

以既有 ELP 專案為基底。入口 lib/main_news.dart，功能在 lib/features/listening_edition/news，沿用第一版的主題、播放、複習與字幕解析。圖檔在 design/news。預覽僅綁定本機，正式入口、正式資料及第一版交接未更動。未提交、推送或部署，請保留目前工作目錄。外層 ELP-Newsroom-V2-Source.zip 是增量原始檔，未包含正式專案、建置輸出或原始新聞及 Podcast 教材。

從 elp 目錄使用 Flutter 3.50.1 和 Python 執行以下命令。若套件資料尚未建立，先執行 flutter pub get --offline 或備妥依賴。

    python tool/serve_news_preview.py --build
    python tool/serve_news_preview.py --open

輸出至 build/news。變更教材清單或音檔後重啟預覽程序。伺服器會在啟動時讀來源，不要把 build/news 當成完整的靜態網站部署。

## 驗收紀錄

- Flutter Web release 建置成功。flutter analyze --no-pub 無問題。flutter test --no-pub test/listening_edition test/news 共 13 項通過，含跨日與播放狀態。
- 專案檢查 audit-v2/news-gate.json 為 PASS_WITH_WARNINGS，0 個阻擋、22 個警告。正式整合前檢視依賴注入、解析器共用及過長方法。
- 外層目錄執行 python news_preview.py news_flow2.py 及 python news_preview.py news_import.py，使用本機 Chrome 與 Playwright。已通過跨篇播放、理解題、對照、查句、Podcast 切換、窄螢幕續播、無音檔三題、收藏重整及複習。截圖見外層 News-*.png。
- 瀏覽器測試採靜音，僅確認音訊時間推進與切換，未逐句人工試聽。手機為瀏覽器模擬，未驗實機、完整讀屏或正式素材上線授權。暫無使用者留存實測。
