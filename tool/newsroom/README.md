# 在另一台電腦試用 Newsroom

在已安裝 Flutter 與 Python 3.11 以上的電腦，把分支拉下來，在專案根目錄執行下列命令。需要能取得專案鎖定的 Flutter 套件。Windows 若用 `py -3` 啟動 Python，可替換範例的 `python`。

```text
git switch --track origin/design/elp-listening-edition
flutter pub get
python -B tool/newsroom/demo.py
python -B tool/newsroom/preview.py --build --debug
python -B tool/newsroom/preview.py --output build/newsroom/demo --port 48140 --open
```

開啟 http://127.0.0.1:48140/ 。內建三篇虛構雙語字幕，可試閱讀題、對讀、查句、填空和收藏。此示範沒有新聞原音，也不需要 Firebase、VPS 或 FFmpeg。

想測試真音訊時，使用另一台電腦有權使用的教材，依 [Worker 手冊](WORKER.md) 或 [自動出刊手冊](RUNBOOK.md) 生成資料包，再把 preview.py 的 --output 改成產物目錄。正式 ELP 的既有啟動入口維持原設計，Newsroom 建置透過本工具選用 lib/main_news.dart。
