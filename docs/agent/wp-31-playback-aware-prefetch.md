# WP-31.4.2 — Playback-aware Prefetch & Clip Lifecycle Recovery（2026-12-01）

狀態：V4 原型實作、Apple foreground / iOS Simulator background QA 通過限定測試；正式 release gate 仍 BLOCKED（真機鎖屏、Android、正式 Firebase、長時間與弱網未驗收）。Feature Flag 預設 false。

## 問題、根因與修正
- V2 原生 clip 進入 error（見 WP-31.4.1），不是單純 UriAudioSource 型別。V3 將 Clip 切換改為 stop/clearAudioSources → rotate capability → 新 ProgressiveAudioSource / ClippingAudioSource（同一媒體及 Lease）；解除 Clip 重新載入完整 URI 並恢復絕對位置。取消由 HTTP request 傳入 NativeCachedPlayback.readCancellable → NativeRangeReader → single-flight gate，等待預算時亦可取消。Clip 重建同步失敗時保留 recovery 路徑；重建期間忽略舊解碼器的非同步 error event，仍以 awaited native operation 判斷失敗。此處事件世代隔離及所有 race 尚需長期壓測。
- V3 兩平台 8s loop 可播放及 clear，但診斷實際發現 macOS 5 次、iOS 3 次 503；AVPlayer 重複長 Range，舊連線等待預算，HttpResponse.done 不能及時反映 peer disconnect。這是 V3 實證原因，不能斷言 V2 每一個 -1008/-1005 都由此造成。
- V4 先驗證 source 與第一段資料，透過 HttpResponse.detachSocket(writeHeaders:true) 接管已驗證的單次 HTTP exchange；監聽 peer FIN/error，立即 cancel；每次 flush，正常回應完整送出後 graceful close，異常/撤權 destroy。避免 response.done 在 detach 自身完成時誤判取消。維持 8 個每世代 HTTP request admission cap、原本 origin global/per-media limit。HTTP GET/HEAD/206/416/安全與實際 TCP peer disconnect 測試通過。未在第一塊預讀完成前 detach，因此該短暫階段的 TCP 斷線即時性仍未完全驗證。無 URL、signature、capability 進入 QA 診斷，只記 byte range、generation、request ID、status、取消、送出 bytes。
- Playback-aware budget：origin miss/single-flight 才扣預算；3 MiB 初始上限不變，96 KiB/s 初始 rate，取得 duration 後平均 bitrate×3×speed（32–512 KiB/s）。position/buffered position ahead >=60s 時不常態補 credit；clip 也停止常態 refill；保留 20s recovery window。向後/在 buffer 內 seek 不全量重置；遠距 forward seek（>30s 且超過 buffered）最多補至 2 MiB，每 10s 至多一次；重開同一版本不重置初始 burst。Gateway 以 profile+version 保留最多32個 in-memory budget，並行/尚在開啟的來源分離控制，登出移除該 profile，close 停止補充。不是精確時間到 byte mapping，也不是硬性 60 秒 buffer cap；VBR/moov/decoder probe 與長 clip、遠距向後缺塊仍需實測。

## V4 原生驗收（30分鐘 AAC/M4A、21,983,528 bytes、localhost fixture、iOS 26.2 Simulator/macOS）
| 項目 | iOS | macOS |
|---|---:|---:|
| cold load | 107 ms | 79 ms |
| 5s cold playback | 3 MiB / 12 GET | 同 |
| 12s cold playback | 3.25 MiB / 13 GET | 同 |
| back seek 後累計 | 3.5 MiB / 14 GET | 同 |
| warm load | 159 ms / 0 新 GET | 61 ms / 0 新 GET |
| warm playback 8s 後累計 | 3.75 MiB / 15 GET | 同 |
| 15分鐘 seek 後累計 | 5.75 MiB / 23 GET | 同 |
| AB 15:00–15:03，24s / 1秒取樣 | 24/24 ready + playing，7次回繞 | 同 |
| AB取樣原始位置範圍 | 900403–902501ms | 900408–902494ms |
| clear clip +5s | 906844ms ready/playing | 906826ms ready/playing |
| 完整序列回源累計 | 6.75 MiB / 27 GET | 同 |
| 503 / 未取消 gateway errors | 0 / 0 | 0 / 0 |
| 結束 | done | done |

V2 在短 8s AB 時已累計 15.5 MiB，且兩平台 error；V4 24s AB 再 clear+play 整個序列共 6.75 MiB，相較減少約56.5%（測試流程長度不同，不是嚴格同時長 benchmark）。第一階段 5 秒的 3 MiB 與 V2 相同，主要改善在 seek/reopen/clip 不重置 burst。Warm load 0 GET 不等於整段 warm play 0 GET，之後尚未快取區段仍新增一塊。原始 log originBytes 是成功回源 payload，不是 TCP wire 或 Firebase 帳單。

## iOS V4 獨立背景 cold cache
AudioService initialized；新 QA cache root；background_start 22:05:32.253647 origin 2,883,584 bytes /12 GET；切換 Settings，paused 22:05:36.531668。第5秒已 3,145,728 bytes /13 GET；第20秒 3,670,016 bytes /15 GET（從第5秒到20秒、均在 paused 之後，增加兩個256KiB Chunk）。第60秒播放位置 60016ms，ready + playing，累計3.5MiB，約56秒背景，done。沒有完整下載，證明模擬器背景狀態仍能下載缺塊；不是 iPhone 真機鎖屏或 Firebase 實測。未測試 buffer 耗盡後重新補充、長時間背景以及音質。

## 驗收與交棒
- 119/119 相關自動化測試通過（WP31.4.1 113 + 6：back seek/reopen、ahead/clip refill、URI rotation、外部取消、TCP disconnect、budget ownership）。全專案 flutter analyze 無問題，git diff --check pass。iOS/macOS QA target build 成功；最後 budget ownership race guard/close stop 強化已通過 analyze/tests，iOS 獨立 background build 使用最後版。正常 lib/main.dart（flag=false）iOS/macOS 重建成功，專用 simulator 已停止。flutter_tts 既有 SPM 維護警告仍在。未跑全專案 flutter test，未重新建置 Android 或 Web。
- 保存 V3 / V4 原始量測至 wp-31-qa-evidence/gateway-v3-ios.jsonl、gateway-v3-macos.jsonl、gateway-v4-ios.jsonl、gateway-v4-macos.jsonl、gateway-v4-background.jsonl。工具 tool/wp31_native_playback_qa.dart 目前 V4、24s AB、獨立 cache 路徑，含匿名 HTTP 診斷；QA 冷測須使用空 cache。
- 真實 iPhone 16 仍 unavailable、ADB 無裝置。下一步 Native Playback QA：iPhone / Android 真機鎖屏10分鐘、背景缺塊與弱網、原生媒體控制、反覆 clip/clear、切換/登出、長播放及 M4A tail moov/MP3/高bitrate、正式 Firebase Signed URL/Range/成本。尤其需驗證 Web/原本 direct/local 播放不回歸及 clip absolute timeline 全平台。
- ELP_NATIVE_STREAM_CACHE=false；未 commit、push、deploy，未改 Firebase 或私人教材。WP31.5 UI 可另行開發，但不得把旗標正式打開直至上述 release gate 通過。
