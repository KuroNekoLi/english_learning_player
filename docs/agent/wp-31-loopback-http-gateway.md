# WP-31.4.1 — Loopback HTTP Gateway & Adaptive Prefetch Control

狀態：第二版原型與測試已實作；Release Gate FAIL，禁止正式啟用。2026-12-01。

## 實作
- LoopbackMediaGateway：每一播放來源獨立 IPv4 loopback listener、隨機 256-bit capability path；限制 host/path/method、拒絕跨 origin、無 redirect、GET/HEAD、單一 HTTP Range（含 suffix）、206/416、Content-Length/MIME、每段 validate、flush、關閉 listener 即撤銷 capability。最多 8 個 HTTP request；遠端 single-flight 並行限制維持原樣。HTTP flush 不等同 native decoder consumption。
- NativeCachePlaybackGateway 建立/關閉 LoopbackMediaGateway，MediaSource.rangeSource 為 LoopbackByteSource；JustAudioPlayerPort 使用 ProgressiveAudioSource(uri)，保留 UriAudioSource setClip 型別相容。既有 StreamAudioSource 路徑保留給原型測試，正式 flag 仍預設 false。Native clip relative position/seek 轉回原媒體 absolute timeline；原生直接串流 clip position 已以 QA 觀察，未完成全平台驗收。
- AdaptivePrefetchBudget：第二版 burst 3 MiB，初始 rate 96 KiB/s，取得 duration 後以平均 bytes/s ×3×speed 計算（32–512 KiB/s）；播放器 pause 停止補充，trusted load/seek/clip 給予 burst 與短暫 20 秒 interactive window。預算扣在 NativeRangeReader 實際 origin miss（cache lookup/single-flight 之後），disk hit 不扣。這是 byte-rate/credit 控制，不是嚴格的音訊時間 ahead cap。
- V1 曾在 HTTP delivery 層扣預算（2 MiB/48 KiB/s），重複 probe/cache hit 亦被扣，原生播放出現等待/載入失敗；已改成 V2。
- 新增 loopback HTTP + budget 測試 7 項，origin miss/single-flight 及 blocked cancellation 測試 2 項。相關回歸 113/113 pass；正式 Firebase 不變。

## 實測（相同 30 分鐘 M4A，21,983,528 bytes，iOS Simulator 26.2 / macOS，本機 fixture）
| 指標 | iOS V2 | macOS V2 |
|---|---:|---:|
| cold load | 104 ms | 118 ms |
| 約 5 秒播放 | 3,145,728 bytes / 12 GET | 同 |
| 約 12 秒播放 | 3,407,872 bytes / 13 GET | 同 |
| 回跳後累計 | 6,553,600 bytes / 25 GET | 同 |
| warm 播放 8 秒後累計 | 9,961,472 bytes / 38 GET | 同 |
| 15 分鐘 seek 後累計 | 13,107,200 bytes / 50 GET | 同 |
| AB loop | FAIL，error/停在 900000ms | FAIL，error/停在 900000ms |
| AB 時累計 | 16,252,928 bytes / 62 GET | 同 |

先前 WP31.3 兩平台約 4.4 秒已下載 21,983,528 bytes。V2 約 5 秒只下載 3 MiB（減少約 85.7%），前 12 秒正常播放，首播改善明確。但多次 seek / reopen / clip 重新補充 burst，額外回源仍偏高，warm 不能宣稱零 GET（已快取範圍可重用、尚未快取的預讀仍新增 GET）。原生 setClip 已不再因 StreamAudioSource 型別而直接拒絕，但實際 AB 仍失敗；iOS 日誌有 NSURLErrorDomain -1008、-1005，macOS 清除 clip 時亦見 MissingPluginException。確切 HTTP/decoder 錯誤因果待追查，不可假定為單一原因。iOS QA 在 loop 後未到 done（clear/cleanup 未確認），已保存部分證據；macOS 到 done。測試未連正式 Firebase，也未重新做 V2 背景/鎖屏/弱網。
原始 JSONL：wp-31-qa-evidence/gateway-v1-ios.jsonl、gateway-v1-macos.jsonl、gateway-v2-ios.jsonl、gateway-v2-macos.jsonl。測試入口 tool/wp31_native_playback_qa.dart 改用 gateway，V2 使用獨立 wp31-gateway-v2-qa-cache。前一階段原始紀錄不覆蓋。

## 尚未關閉的 gate
1. AB/clearClip/seek 原生資源錯誤：增加不含 capability/簽名的 HTTP status/range/cancel/active-request 診斷；確認 clip 重建時舊 request、flight、budget 的生命週期與取消。不能只憑型別相容認定修復。
2. 預算重置：按實際 playback position/buffered position、seek generation、已覆蓋 byte ranges 分離啟動/遠距 seek 預算；back seek/clip/reopen 不應每次全量重置，需避免 native probe starvation；不同 source 共享 flight 時的 budget ownership 仍需驗證。V2 不是嚴格的 forward-buffer 秒數限制。
3. 進行 V2 或修正版長時間/弱網、M4A tail moov、MP3、背景缺塊下載、Android/iPhone 真機鎖屏，以及正式 Firebase Range/授權驗收。
4. 維持 ELP_NATIVE_STREAM_CACHE=false；暫緩 WP31.5 UI 與正式發布。未 commit/push/deploy。

正常 main target 恢復：iOS Simulator xcodebuild BUILD SUCCEEDED；macOS Debug build 成功，兩者 ELP_NATIVE_STREAM_CACHE=false；專用 simulator QA 已終止並 shutdown。
