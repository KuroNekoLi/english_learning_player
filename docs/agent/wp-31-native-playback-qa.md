# WP-31.4 — Native Playback QA（2026-12-01）

結論：iOS Simulator 編譯 PASS；Native 播放 QA 部分完成；Release Gate FAIL/BLOCKED，ELP_NATIVE_STREAM_CACHE 預設 false，不啟用正式使用者。已確認兩項發布阻礙：Apple 平台冷快取全檔預載，以及 StreamAudioSource 與既有 setClip 不相容。

## 環境與方法
- Flutter 3.50.1 / Dart 3.14.0、Xcode 26.2、just_audio 0.10.6。iOS 26.2 iPhone 16 Simulator、macOS 本機。真實 iPhone 配對紀錄 unavailable；ADB 無裝置。
- 自產 30 分鐘 AAC/M4A（mono 44.1 kHz、96 kbps encoder target、faststart），實際長度 21,983,528 bytes、1800 s；不使用私人教材。工具：tool/wp31_native_playback_qa.dart。QA-only entrypoint 使用本機 HTTP Range fixture、獨立 cache root、實際 JustAudioAdapter/AVPlayer；第二輪起有 EnglishAudioHandler/AudioService。音量 0，確認 position/state 而非聽覺品質。未用正式 Firebase/Auth。
- originBytes/originRequests 是快取 reader 回源成功 payload 與請求計數，serverServedBytes 是 HTTP server 提交/flush 的資料量（不是 TCP wire bytes 或 Firebase 計費流量）。本機高速環境不代表 WAN。
- raw evidence: [iOS cold/warm](wp-31-qa-evidence/ios-cold-warm.jsonl)、[iOS process restart](wp-31-qa-evidence/ios-process-restart.jsonl)、[iOS background](wp-31-qa-evidence/ios-background.jsonl)、[macOS cold/warm](wp-31-qa-evidence/macos-cold-warm.jsonl)。第二次 iOS 的 cold_* 標籤實際是重啟後重用完整磁碟快取，不能視為 cold。

## 結果
| 項目 | iOS Simulator | macOS |
| --- | --- | --- |
| Native 編譯 | PASS（正常 main 與 QA target xcodebuild BUILD SUCCEEDED） | PASS（QA target） |
| Direct load 單次 | 521ms（第一輪） | 3021ms |
| Cold cache load | 133ms | 83ms |
| 約 4.4 秒播放後 | 84 GET / 21,983,528 bytes / 100% | 84 GET / 21,983,528 bytes / 100% |
| Warm load | 89ms | 46ms |
| 同次重開、回跳、15 分鐘 Seek | 0 額外 origin GET | 0 額外 origin GET |
| App process restart | 0 額外 origin GET（第二輪） | 未測 |
| Direct setClip | 接受，播放位置在 clip 相對區間；未驗證精準 AB UI 座標 | 同左 |
| Cache setClip | FAIL：AudioEngineException(platform)，復原後進入 error | FAIL：同左 |
| Background | PASS 限定：模擬器切換 Settings，paused 20:45:13.309528；播放至 60.012s（20:46:10.156714），約57秒背景；audio_service initialized=true | 未獨立測試 |
| 真機鎖屏/弱網/正式 Firebase | BLOCKED/未驗證 | 未驗證 |

## Root cause / corrective work
1. just_audio.dart setClip 要求 playlist 僅一個 UriAudioSource；StreamAudioSource extends IndexedAudioSource，不是 UriAudioSource。因此 cache clip 和 clearClip 不相容，切換來源也有受影響風險。原生直接 URL 可進入 clip，但 position 可能是 clip-relative，需另驗證映射。
2. 實測 iOS/macOS 首播約 4.4 秒已回源整份 30 分鐘 M4A。just_audio 內部代理 stream.listen(response.add) 缺少明確 backpressure，但直接 AVPlayer 在本機同樣預讀大量 bytes，不能將問題單獨歸因代理。需要可量測的 demand/backpressure/prefetch budget；若採自有 loopback gateway，以 ProgressiveAudioSource/UriAudioSource 保留 clip API，必須正確實作 range、cancel、授權、token capability 與 throttle，並驗證不影響 AVPlayer/ExoPlayer 的 seek 與背景。或者原生平台 DataSource adapter。不能只換代理就宣稱修復。
3. Background 測試已完整預載音檔，不能證明背景缺塊下載或鎖屏持續下載。下一階段需 WAN-like latency/bandwidth、冷/熱、M4A moov at end、MP3、過期、弱網、10 分鐘真機鎖屏、Android 真機、iOS 真機、macOS 背景/睡眠（睡眠不保證播放）、系統媒體控制與權限撤銷。所有 gate pass 前不得啟用 flag。

## 重跑
生成 fixture（Mac shell，勿提交音檔）：
```sh
ffmpeg -hide_banner -loglevel error -f lavfi -i 'anoisesrc=color=pink:amplitude=0.025:sample_rate=44100' -t 1800 -ac 1 -c:a aac -b:a 96k -movflags +faststart -y /tmp/elp-wp31-qa/fixture.m4a
flutter build ios --config-only --simulator --debug --no-pub -t tool/wp31_native_playback_qa.dart --dart-define=ELP_NATIVE_STREAM_CACHE=true
cd ios
xcodebuild -workspace Runner.xcworkspace -scheme Runner -configuration Debug -sdk iphonesimulator -destination 'generic/platform=iOS Simulator' BUILD_DIR="$PWD/../build/ios" CODE_SIGNING_ALLOWED=NO -disableAutomaticPackageResolution build
```
使用專用 simulator 安裝 QA Runner.app；將 fixture 複製至 app data container Library/Caches/wp31-qa-fixture.m4a；launch 後讀 wp31-qa-result.jsonl。初始 cache root 必須不存在才能叫 cold。重開 App 保留該 QA cache root 可測 process restart。背景另加 --dart-define=ELP_QA_BACKGROUND_ONLY=true，建立獨立新 cache root，播放時 simctl launch com.apple.Preferences 並檢查 lifecycle paused。macOS 同 target 以 flutter build macos --debug --no-pub 建置；QA fixture 放 app sandbox cache 子目錄 com.linli.englishlearningplayer；不得安裝至正式使用者裝置。
QA app 不是正式 App，驗收結束恢復 main target。未 commit/push/deploy。

正常 main target 已恢復：iOS Simulator xcodebuild BUILD SUCCEEDED、macOS Debug build 成功，兩者 ELP_NATIVE_STREAM_CACHE=false。QA 產物只安裝至專用 simulator。
