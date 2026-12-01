# WP-31 — 跨平台 Media Cache Manager 設計規格

狀態：WP-31.1–31.3、31.4.1–31.4.2 Native 實作完成；Apple 階段驗收通過。WP-31.4 真機、長時間弱網及正式 Firebase 發布驗收待完成；旗標預設 false。WP-31.5、31.6 延後（2026-12-01）。承接 WP-04、WP-18、WP-28、WP-29、WP-30。
目標：重複聽教材與回跳時重用已讀取的媒體 bytes，保留背景/鎖屏、逐句循環、離線下載和帳號隔離。非目標：自動下載全部教材、取代 MediaStore、改變 Firebase 規則或上傳快取。

## 1. 現況與決策
- just_audio 0.10.6 + audio_service 0.18.19。JustAudioPlayerPort.load 現用 setUrl/setFilePath；PlaybackSnapshot.bufferedMs 是播放引擎回報的緩衝末端，不是磁碟快取覆蓋率。Android 30 秒 back buffer 的工作區異動獨立保留。
- MaterialPlaybackService._openSource 優先當前離線副本，否則呼叫 FirebaseSyncRuntime.openStream，失敗時依既有規則回退舊離線副本。MediaStore 管理已驗證的持久教材，不得混入串流快取。
- AccountScope.ownerId 是本機登入 profile（reader UID 也獨立）；cloudUid 是雲端 owner。StoredAudioAsset 可能仍指向舊離線版本，不能當作遠端版本權威。CloudMaterialMetadata 才有遠端 sha256、byteLength、mediaType、storagePath；requestPlaybackUri 已驗證 URL 與 metadata 路徑。
- 採用共用 Dart 管理政策與可替換的 byte-range backend，首選 native 共用 range-cache prototype + just_audio StreamAudioSource 接線；實驗性 API 必須通過 release gate。未通過則保留 direct HTTPS，後續評估 Media3 CacheDataSource / AVAssetResourceLoaderDelegate adapter。第一期不 fork 播放器、不增加全域明文網路權限。
- 不直接使用 LockCachingAudioSource：本機 0.10.6 _fetch 會啟動整檔 GET，遠端 seek 可能再發額外請求；無法保證按需、可中斷、容量上限和部分資料持久重用。可作比較基準，不作預設 backend。

## 2. 元件與介面
建議 lib/core/media_cache/：cache_key.dart、cache_policy.dart、media_cache_manager.dart、cache_index.dart、cache_backend.dart、range_fetcher.dart、cache_lease.dart、cache_factory_native.dart、cache_factory_web.dart；播放器 SDK 接線放 core/audio，Riverpod account-scoped provider 與 settings 層分開。
MediaCacheManager.open(descriptor, authorize) -> CacheLease?；readRange(lease, start, endExclusive) -> byte stream；release(lease)；invalidate(materialId, version)；clear(scope)；trim()；stats()；close()。均為概念介面；實作前依現有命名調整。
- RemotePlaybackDescriptor：profileId、cloudUid、materialId、sha256、byteLength、mediaType、storagePath、ephemeral authorized URI/expiry；URI 不持久化。openStream 由 Uri? 升級為 descriptor，或新增相容 API；FirebaseSyncRuntime 仍負責 consent、tombstone、字幕與進度 hydration。伺服器契約非必要不變。
- CacheKey = SHA256(canonical encoded [schemaVersion, profileId, cloudUid, materialId, sha256])；使用長度明確/JSON array 編碼防分隔符碰撞；scope 使用雜湊目錄；同一媒體即使 Signed URL 簽章不同仍命中；不同 reader、owner、版本絕不共用。cache key 不當成授權憑證。
- CacheBackend 負責 bytes、索引及原子寫入；Manager 負責配額、TTL、lease、授權 generation 與生命週期。RangeFetcher 僅使用已驗證 HTTPS endpoint，按 range 取資料並重新驗證；不接受任意外部 URL。避免在 log 印 URL/簽章、字幕或真實 UID。
- MediaSource 擴充可選 cache handle/descriptor；AudioPlayerPort 接受 source（或新增 loadCached）並保留既有 file/blob/HTTPS 介面與 release 語義；JustAudioAdapter 在切換/取消/失敗時先解除底層 reader 再 release lease。禁止在 Widget dispose 時清除快取。
- 每次開啟雲端教材先取得現行授權與版本，再查快取；命中亦不得跳過 server 授權。暫時離線只允許原本明確離線下載之既有行為，不承諾串流快取可離線。完全快取也不自動變成 offlineReady，不更新 downloadedAt、不產生 outbox。

## 3. Native 資料面
初版設計固定 256 KiB byte chunks（可調，最後一塊依 length），按播放器實際 request 缺塊合併抓取，禁止背景全庫預抓；先保留現有原生 forward/back buffer。流量與首播延遲驗收後才調整 chunk 大小。區間為 [start,end)，不將播放時間當成 byte offset，M4A seek 由 demuxer 處理。
- hit：只讀已提交且長度/校驗一致的塊；miss：同 key/chunk single-flight，並行 range 受限（初始每媒體 2、全域 4），流式回傳，不把整檔放 RAM。重疊讀取共享工作；最後 consumer 取消後取消未完成網路作業。不可為填滿快取繼續獨立下載。
- 上游要求 206 且 Content-Range 起訖、total、Content-Length（若有）符合 descriptor；identity encoding，拒絕越界/不符/416。200 僅允許明確的完整物件讀取且不做隱性全檔下載，常規 range 被忽略時回退 direct HTTPS（不寫快取）；不混合不同版本。403/過期由 runtime 重新授權一次同版本；拒權/刪除/換版本停止舊 source，不得藉 fallback 繞過授權。5xx/網路依有限重試與既有播放器提示處理。
- Cache root 使用 path_provider 對應 app-private caches（Android cacheDir、Apple Library/Caches），不加入 iCloud 備份；與 media/、SQLite 教材庫、WP-29 背景下載暫存完全分離。快取 index 建獨立本機 SQLite 或可重建 manifest，非同步 SSOT，不需要改教材 DB schema。
- index：key、scope、versionHash、size、mime、chunkIndex、byteLength、chunkDigest、lastAccessAt、state；不存 signed URL。chunk 先同目錄 .part，完成長度與 digest 檢查後 atomic rename，再 transaction 標記 ready；crash recovery 清理孤兒、缺檔索引與 .part；完整覆蓋可計算全檔 SHA256，失敗清除版本。局部 digest 僅驗證本機完整性，非遠端整檔真實性證明。
- 索引不一致、容量不足、I/O 失敗：快取 miss 或停止寫入，仍可按需串流；授權失敗不回退未授權資料。lease pin 活動來源；clear/evict 不碰活躍塊，切帳號則取消讀寫、解除 pin 再刪除。generation guard 阻止舊 async 任務在 logout 後發布快取。

## 4. 生命週期及容量
初始政策（可調，非平台預設）：Android/iOS 1 GiB、macOS 2 GiB、Web 後續最多 512 MiB；皆為每裝置/應用總上限，不因多帳號倍增。30 天未讀取 TTL；LRU 以媒體/塊最後實際讀取時間（合併 touch 寫入）為序。包含 .part、已保留寫入額度及 index 的實際使用量；預留不足時先 trim，仍不足就 bypass cache。可設定 0 關閉快取，且停止新寫入。
- 離開畫面、鎖屏、背景、正常結束及重啟：保留；被 OS 清除視作 miss。禁止為維護快取而新增背景下載服務；audio_service 現有播放生命週期不變。
- 切教材釋放舊 lease；當前來源可暫超政策新上限但不再寫入，釋放後 trim。手動清除先刪非活躍項，活躍項標記待刪並在釋放時完成；UI 回報待清除量，不假報 0。
- 登出/切換：main_native.beforeAccountChangeProvider 中先 closeForAccountChange 停止播放器/釋放 source，再 cancel/await cache jobs、刪舊 profile cache，最後切換 scope；清理失敗記待刪標記且封鎖舊 generation，重啟優先清理。Web 同樣接既有 account switch hook。撤回 consent/確認拒權/墓碑立即封鎖並清理對應快取，活動串流停止；無法即時得知遠端撤權是既有短期 URL 的限制，下一次 open/refresh/同步確認後生效。
- 遠端版本變更：新開只讀新 sha；舊串流標記失效並依產品策略停止重開，待釋放刪除。舊明確下載檔不受影響。不得刪除使用者匯入、離線下載、SRT、收藏或進度。
- settings：顯示實際 cache bytes / cap、清除快取、開關、容量選項；離線媒體用量獨立。不要以 bufferedMs 推算磁碟大小。只記匿名/本機 hitBytes、originBytes、requestCount、evictions、startup latency、seek latency、rebuffer 次數；不新增雲端 telemetry。

## 5. 平台選型與安全
Native prototype：StreamAudioSource.request(start,end) 回正確 sourceLength/contentLength/offset/MIME；just_audio local HTTP proxy 需 loopback 設定，僅 loopback、不可全域 ATS/cleartext 放寬。測試 iOS 鎖屏、Android service、macOS sandbox、M4A tail metadata、clip/AB、取消及多路音源。若 proxy 在背景不可靠，不能發布；回到 direct HTTPS，Android 可用 Media3 SimpleCache + CacheDataSource + 穩定 CacheKeyFactory（需 plugin 接線，避免雙重淘汰索引），Apple 可用 AVAssetResourceLoaderDelegate（需原生 adapter）；政策與帳號隔離仍共用。
Web 階段一：NoopMediaCacheBackend，保留 HTML5 audio 與現有 WebMediaStore；不改 OAuth、Hosting SW 或瀏覽器背景策略。階段二：先驗證 OPFS/IndexedDB、StorageManager.estimate、跨分頁鎖及 quota，優先完整已驗證 cache blob 播放；需要部分串流時才設計同 origin SW 合成 206、授權隔離/CORS/更新版本/多 tab lease；Cache API 不直接存 206。不得把私有 signed URL response 放公共 SW cache，也不宣稱 Web 鎖屏能力與 native 等同。失敗即 bypass。origin quota 與離線資料共用，不因快取造成離線教材被淘汰。
官方參考：
- https://pub.dev/documentation/just_audio/latest/ （StreamAudioSource、LockCachingAudioSource 實驗性及 localhost proxy）
- https://developer.android.com/media/media3/exoplayer/network-stacks （SimpleCache/CacheDataSource）
- https://developer.apple.com/documentation/avfoundation/avassetresourceloaderdelegate
- https://developer.apple.com/documentation/foundation/using-the-file-system-effectively
- https://developer.mozilla.org/en-US/docs/Web/API/Storage_API/Storage_quotas_and_eviction_criteria

## 6. 分期與驗收
WP-31.1：凍結 descriptor、CacheKey、policy、lease、index/fake backend；測試跨 UID/reader/版本、URL 變化、TTL/LRU、cap、active pin、並發清理、crash recovery。
WP-31.2：native range backend + 本機 HTTP fixture（206、200、416、401/403、過期、截斷、錯誤 total、斷線、取消、重疊、M4A moov at end）；對照直接串流 origin bytes，確認 cache hit 不新增 media GET，不額外整檔下載。測試單次簽發仍需要；重新授權拒絕不得命中。
WP-31.3：feature flag 預設 off；接 MaterialPlaybackService、AudioEngine、JustAudioAdapter、帳號切換與撤權。驗證 source release、上一句、repeat/clip、倍速、跨裝置續播、舊離線版本與下載不受影響；flutter analyze/test、Android/iOS/macOS build。
WP-31.4：Android、iPhone、macOS 實機：冷啟、熱啟、跨重啟、弱網 2–5 秒、背景/鎖屏 10 分鐘、進度跳轉、藍牙中斷、登出競態、系統清快取。記錄對照 baseline：首播/seek latency、rebuffer、origin bytes。建議門檻：同已快取區段再次讀取零媒體 GET、無未授權資料、無額外全檔 GET、背景播放不退化；首播 p95 不超 baseline + 200ms（初始候選，依真實基線調整）。不通過則維持 flag off。
WP-31.5：Deferred。取消本期完整 Storage Management UI；保留自動 LRU/TTL 與容量管理，簡易容量顯示／清除入口日後按需求評估。Native 啟用及回退仍受 WP-31.4 發布驗收約束。
WP-31.6：Deferred。Web 保持現有 HTML5 audio、瀏覽器緩衝及 HTTP 快取，不新增 Service Worker/OPFS 媒體快取；實際需求或流量證據足夠再評估。
最新實作與證據以 [WP-31.4.2](wp-31-playback-aware-prefetch.md) 及 [交棒文件](wp-31-media-cache-manager-handoff.md) 為準。未通過 WP-31.4 最終驗收前不得啟用正式快取；合併程式碼不等同發布。
