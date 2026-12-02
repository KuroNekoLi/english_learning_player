# WP-31.1 — Media Cache Core 交棒（2026-12-01）

共用 Dart 核心已建立於 lib/core/media_cache/，正式播放器未接線。
- descriptor/key：遠端版本與 profile/cloud UID 隔離；URL 不進索引；open 每次要求 authorize callback；到期、外部 lease、失效版本及登出舊 lease 拒絕讀寫。
- manager：序列化 backend 操作；chunk 索引與尾塊長度、SHA-256 局部完整性、重複寫入去重、同版本衝突拒絕；全域 committed payload cap、LRU、TTL、pin、手動延後清除、revocation 與 epoch 防止延遲授權復活。
- backend：抽象 recover/read/put/update/delete；FakeCacheBackend 以記憶體模擬重開與孤兒/缺檔/待刪復原。沒有真正持久化或 HTTP。
- 驗證：14 個核心測試、39 個既有播放器/介面回歸，共 53 通過；核心 targeted flutter analyze 無問題；dart format。
- 限制：cap 尚不含 .part/索引/檔案系統 overhead；native backend 需實作原子發布與持久化 revoke/cleanup failure recovery。暫無同 profile 登出後重新啟用 API，需在整合階段以新 session 或顯式受驗證的重新啟用處理。授權 callback 尚未接 Firebase；descriptor 不自行驗證簽章與遠端 metadata 綁定。單一 manager 實例契約，無跨程序鎖。
- 下一步 WP-31.2：disk backend、HTTP Range fixture、並行讀取與取消、配額 reservation、完整檔驗證及 crash recovery 實測。WP-31.3 才接入播放，feature flag 預設關閉。
未 commit/push/deploy；未執行全專案測試或實機驗收。

## WP-31.2 — Native Range Cache 原型（2026-12-01）

新增 native_cache_backend.dart、range_fetcher.dart、native_range_reader.dart、cache_factory_native.dart。
- Android/iOS/macOS 共用 dart:io 後端；工廠使用 path_provider app-private cache 目錄 stream-media-v1，手機 1 GiB、macOS 2 GiB。未接入 provider，Web 不匯入 dart:io。
- 索引與資料分檔：雜湊 identity 檔名、JSON metadata、bin payload、.part flush/rename，先資料後索引；recover 清理孤兒、缺檔、待刪、殘留暫存。scope/version cleanup journal 先持久化刪除意圖，重啟繼續清除。整檔覆蓋時串流計算 SHA-256，失敗淘汰該版本。
- NativeRangeFetcher 對 Firebase bucket、path、HTTPS、簽章參數及 206/Content-Range/total/encoding/length/MIME 驗證，拒絕 redirect、200/416/401/403、錯誤 range、截斷。200 不主動讀完整 response。HTTP client 單請求、timeout、最後 consumer 取消時 force close。
- NativeRangeReader 每次只讀需求的 chunks，單一 chunk single-flight，預設全域 4、每媒體 2；重疊請求合併、取消單一 consumer 不影響其他人、最後 consumer 取消或 scope revoke 停止工作。磁碟 FileSystemException 嘗試回源，授權錯誤不得降級繞過。跨重啟必須先重新授權。
- 邏輯 quota 按 payload + 每塊 4096 bytes（兩份 metadata 上限）保守計費，序列化 publication，已含 .part payload 發布成本；不等同精確 filesystem allocated bytes、directory/marker overhead。尚未實作大型區間合併（每 miss 1 chunk），亦未量測 256 KiB 的最佳效能。
- 測試：WP-31.1 14 + Native 17 + 原播放器 39 = 70 全通過；targeted analyze 無問題，format、git diff --check 通過。fixture 用本機 HTTP 及小型合成 bytes；磁碟後端真的重建，cold 2 GET/warm+reopen 0 additional GET；tail seek、重疊、拒權、錯誤 206、full digest、corruption、journal、並行及取消均有測試。取消最後 consumer/併發以可控 fake fetcher 驗證，尚未直接量測真實 socket 流量。
- 剩餘：正式 Firebase Range/真實 M4A demuxer 與 moov seek、手機/桌面 background playback、實際 OS cache purge / power-loss、持久化 intent 寫入失敗的處理策略、實際磁碟 allocation/free-space、signed URL 到期重授權一次與 direct HTTPS fallback（WP-31.3）、同帳號重新登入 session reactivation、Web backend、完整專案驗收。沒有改動 Firebase、沒有新依賴或部署，未 commit。正式播放器仍走既有 HTTPS，不能宣稱 production 快取已啟用。

## WP-31.3 — Playback Integration（2026-12-01）

狀態：程式接線完成，實驗性 feature flag 預設 false；平台建置與實機 release gate 未完全關閉。
- ELP_NATIVE_STREAM_CACHE=true 為 compile-time opt-in。僅 native main 的正式 Firebase bucket 有 gateway；Web、emulator 與未設旗標仍走原本 HTTPS 或本機檔。沒有 Firebase Functions、Rules 或教材 DB migration。
- MaterialPlaybackService 保留當前完整離線副本優先，雲端 descriptor 由 FirebaseSyncRuntime 使用當前 CloudMaterialMetadata 與現有 signing callable 取得。V4 X-Goog-Date/Expires 解析；不持久化 URL。provider 捕捉 account epoch 防止簽發途中切帳號後復活；每段讀取及回傳前檢核本機 consent、tombstone、catalog version 與 session。
- MediaSource/MediaByteSource 抽象、RangeAudioPlayerPort 與 CacheStreamAudioSource (just_audio experimental) 接線，first chunk preflight、offset/length/content-type 正確、播放器解除 source 後釋放 lease。預讀後再 revoke 不得交付 bytes。原本 audio_service、back buffer、clip/seek/速度、字幕與進度鏈路保留；未使用 Web 的 StreamAudioSource（避免整檔 base64）。
- URL 到期前更新；403/401 每區段最多重授權一次，第二次拒權使版本失效並清理；更新 URL 必須完全符合原 profile/owner/material/hash/length/MIME/path。只有確認 Range unsupported 可使用重新授權同版本 direct HTTPS；初始 load 失敗回退，播放中 unsupported 則下一次開啟 direct，未做無縫切換。解析失敗及授權/版本失效不做 cache fallback。簽章遠端驗證仍由現有 callable 及 GCS 負責。
- Account change / sync disabled hook：先停止播放器，再取消工作與 scope cleanup；同帳號後續 fresh authorization 可重啟，但舊 epoch/lease 不可復活。清除失敗不阻止登出/撤回；journal 嘗試復原，持久化 intent 寫入本身失敗仍為風險。舊離線下載與使用者匯入不受清理影響。
- Android network security config 只例外 127.0.0.1，Apple ATS NSExceptionDomains 只例外 127.0.0.1；無全域 cleartext/NSAllowsArbitraryLoads。macOS 既有 client/server entitlement 保留。參考官方 Android network security configuration、Apple NSAllowsLocalNetworking/NSExceptionDomains 及 just_audio 文件。
- 最後一版全專案 flutter analyze 無問題；相關測試 104/104（其中快取 41：WP31.1 14、31.2 17、31.3 10；含原本播放器與同步測試及新 range lifecycle 測試）。format、git diff --check 通過。未執行全專案 flutter test。Android Debug APK 與 macOS Debug App 在最後拒權強化前成功編譯，flag=true 但無正式 Firebase 參數，僅 compile check，最後強化後重新 analyze/test。iOS Simulator build 嘗試兩次遠端逾時，log 未確認成功且 Runner 產物仍為 11/27；不能算通過。既有插件 flutter_tts/shared_preferences_android KGP 與 flutter_tts SPM 提示待後續維護。
- 重要 BLOCKER：just_audio 0.10.6 內建 loopback proxy 使用 stream.listen(response.add) 而非明確 backpressure，stream error 也可能被代理忽略。現有原型按 reader request 串流 chunk，但 native 解碼器若請求開放式 range，尚無證據證明不會提前取整檔；不可宣稱節省正式 Firebase 流量。WP-31.4 必須量測 origin bytes、abort、長音檔初播、seek/AB、背景鎖屏及 proxy 錯誤傳遞；若不達標改採自有有 backpressure 的 loopback HTTP gateway 或原生 adapter，維持 flag off。loopback URL capability 暴露及 proxy handler lifecycle 需實機安全審查。
- 未 commit、push、deploy；未裝置安裝/修改 Firebase。下一步先補 iOS build，再 WP31.4 實機 QA，不應直接啟用正式使用者。

## WP-31.4 部分驗收（2026-12-01）

iOS Simulator BUILD SUCCEEDED。實際 30 分鐘 M4A 在 iOS/macOS 重現全檔預載與 StreamAudioSource setClip 不相容，Release Gate FAIL；iOS 模擬器約57秒背景播放成功（全檔已預載），真機鎖屏、Android 真機、正式 Firebase 待驗收。詳見 [Native Playback QA](wp-31-native-playback-qa.md) 與原始 JSONL；保持 flag off。

## WP-31.4.1（2026-12-01）

Loopback HTTP Gateway 與 origin miss Adaptive Prefetch Budget 已實作。兩 Apple 平台 V2 約 5 秒回源 3 MiB（舊 20.96 MiB），cold load 104/118ms；113 項相關測試通過。AB 原生 HTTP 資源錯誤及反覆重置預算仍為發布阻礙；iOS QA 未到 done，macOS 到 done。維持旗標 false。見 [WP-31.4.1 報告](wp-31-loopback-http-gateway.md) 與 JSONL 證據。

## WP-31.4.2（2026-12-01）

V4 Clip URI 世代與 TCP 斷線取消、playback-aware budget 已實作。iOS/macOS 24s AB 各7次回繞、clear 後繼續播放、0個503/未取消錯誤，完整測試序列6.75MiB；iOS Simulator 約56秒背景且有缺塊回源。119相關測試與全專案 analyze 通過；真機鎖屏/Android/正式 Firebase/長時間弱網 gate 仍未關閉，維持旗標 false。見 [WP-31.4.2 報告](wp-31-playback-aware-prefetch.md) 與 JSONL。

## 本期範圍收斂（2026-12-01）

Native 開發成果可合併 main，預設旗標仍關閉。WP-31.4 剩餘發布驗收保留，不標記為通過。WP-31.5 完整儲存管理 UI 與 WP-31.6 Web Cache Backend 標記 Deferred；Web 維持既有串流，日後依實際使用需求評估。簡易清除快取 UI 非本期必要。
