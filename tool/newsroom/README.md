# ELP Newsroom

一般安裝或開發使用預設的 `lib/main.dart`。切換到最新 `main` 後執行 `flutter pub get` 和 `flutter run`。Android Debug 可用 `flutter build apk --debug`。正式帳號與同步沿用各平台原有設定，首次登入仍會詢問同步選擇。

首頁優先顯示已下載且有選取中英字幕軌的本機教材。預設索引最近六份有字幕的離線教材，另讀仍在本機的已收藏篇目。匯入音訊加雙語 SRT 請到「教材庫 → 新增 → 匯入媒體」。只有字幕時可用頂部匯入或「Podcast → 匯入節目字幕」。後兩者、Newsroom 書籤及複習狀態只存在本機目前身分，不會回寫正式收藏。設定中的本機重置也會清除該身分的 Newsroom 紀錄。

隨附七篇標示為「ELP 原創練習」的文字教材，含一篇節目稿。它們是閱讀練習，沒有原音。要用實際新聞原音出刊，請使用下面的本機流程。長期規劃見 [產品建議](../../docs/newsroom-roadmap.md)。

## 用同一個 App 驗證 Worker 期刊

在已安裝 Flutter 與 Python 3.11 以上的電腦，把分支拉下來，在專案根目錄執行下列命令。需要能取得專案鎖定的 Flutter 套件。Windows 若用 `py -3` 啟動 Python，可替換範例的 `python`。

```text
flutter pub get
python -B tool/newsroom/demo.py
python -B tool/newsroom/preview.py --build --debug
python -B tool/newsroom/preview.py --output build/newsroom/demo --port 48140 --open
```

開啟 http://127.0.0.1:48140/ 。內建三篇虛構雙語字幕，可試閱讀題、對讀、查句、填空和收藏。此示範沒有新聞原音，也不需要 Firebase、VPS 或 FFmpeg。

想測試真音訊時，使用另一台電腦有權使用的教材，依 [Worker 手冊](WORKER.md) 或 [自動出刊手冊](RUNBOOK.md) 生成資料包，再把 preview.py 的 --output 改成產物目錄。本工具使用同一個 lib/main.dart，加上 ELP_WORKER_ISSUE=true 來讀取本機伺服器驗證過的 assets/news.json 與原音，取代內建選讀。這個資料來源尚未部署到正式雲端。
