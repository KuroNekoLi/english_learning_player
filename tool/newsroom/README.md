# ELP Newsroom

從 [每日出刊與 App 驗收](DAILY.md) 開始。一般開發用 `flutter pub get`、`flutter run`，Android Debug 用 `flutter build apk --debug`。同一個 lib/main.dart 會讀取既有雲端教材目錄和可用的期刊。沒有固定展示教材，也不需要切換編譯旗標。

「今日」有每日精選、最新上架及往期。未下載的共用教材能先瀏覽，收藏、查句、閱讀和練習依可用資料呈現。近期本機中英字幕索引最多六份，另讀已釘選的離線教材。個人媒體從「我的 → 我的教材」匯入，純字幕從「我的 → 匯入雙語字幕」或 Podcast 進入。這些純字幕、Newsroom 書籤及練習進度保存在目前裝置及身分，重置時清除。帳號、同步、單字庫和共用雲端教材入口在「我的」。沒有修改權限規則。

## 用同一個 App 驗證 Worker 期刊

在已安裝 Flutter 與 Python 3.11 以上的電腦，把分支拉下來，在專案根目錄執行下列命令。需要能取得專案鎖定的 Flutter 套件。Windows 若用 `py -3` 啟動 Python，可替換範例的 `python`。

```text
flutter pub get
python -B tool/newsroom/demo.py
python -B tool/newsroom/preview.py --build --debug
python -B tool/newsroom/preview.py --output build/newsroom/demo --port 48140 --open
```

開啟 http://127.0.0.1:48140/ 。內建三篇虛構雙語字幕，可試閱讀題、對讀、查句、填空和收藏。此示範沒有新聞原音，也不需要 Firebase、VPS 或 FFmpeg。

實際音訊請依 [Worker 手冊](WORKER.md) 或 [出刊手冊](RUNBOOK.md) 建立版本，再將 --output 指向版本根目錄。預覽服務會把 DAILY.json 指向的已驗證內容提供給正式入口。沒有 DAILY.json 的舊目錄相容 CURRENT 單期。請勿公開私人輸出或測試 APK。
