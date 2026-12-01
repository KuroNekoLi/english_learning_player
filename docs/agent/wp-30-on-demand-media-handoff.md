# WP-30 教材目錄與按需媒體

## 行為

- 開啟同步後，教材庫會從 Drift 讀取整個雲端資料夾與教材清單。字幕內容、教材配對及確認的播放進度可先於音檔入庫。續播沿用先前版本的教材 ID。
- 開啟教材時優先使用當前離線副本；沒有副本或遠端已更新時走授權串流。有舊版離線副本時，無法連線仍可使用。重新下載新版會更新同一教材的離線資產。
- 教材更多選單提供「下載供離線播放」和「更新離線檔」。既有手機原生下載可從 App 私有暫存重接；SQLite v20 記錄使用者明確請求的版本，目錄同步不排全量音檔。舊裝置既有檔案會保留。

## 本機驗收

- `flutter test` 涵蓋 v19 升級、教材目錄與下載意圖的帳號隔離、離線副本優先、新版沿用教材 ID，以及教材選單的播放和下載分流。
- `npm run test:firebase` 執行 Rules、簽發處理器測試及兩裝置 Emulator 測試，驗證子資料夾歸屬、雙語 SRT 原始內容、同步前後的續播與衝突處理、按需下載，以及 Callable 拒絕匿名與舊版請求。簽發處理器的成功案例使用替身簽章。
- Chrome 測試涵蓋瀏覽器私有媒體存取和 Firebase Emulator 的授權下載。正式 Storage 的簽署 GET、seek 與實際裝置生命周期仍列為發布驗收。

## 正式發布證據（2026-12-01）

- `openMaterialPlayback` 已部署到既有的 `english-learning-player-auth` 專案（`us-central1`）。IAM Credentials API 已啟用。既有 Function 執行帳號獲得作用在自身服務帳號資源的 Token Creator 權限，供 Google Cloud 簽署用。正式 Callable 拒絕匿名 POST，回應 HTTP 401；Hosting origin 的預檢回應 HTTP 204。
- Firebase Hosting 已發布新版。入口 HTML 和 bootstrap 帶有各自依內容計算的版本參數，HTML 與兩個 JavaScript 入口會重新驗證快取。正式 Chrome 重整已取得新版；用既有唯讀帳號開啟同步，能從子資料夾串流尚未下載的雙語教材，從開頭跳到 33:37 後繼續播放，重開從 33:59 續播。返回清單仍顯示「可串流」。
- iPhone 16 已完成簽章 Release 建置、就地安裝與啟動。等待實機播放與跳轉的操作回報。

## 持續驗收

1. 確認 `openMaterialPlayback` Callable 與 `syncProgress` 同區域。2026-12-01 查到後者在正式專案的 `us-central1`。客戶端建置區域須與部署一致。
2. 確認 callable 使用的 Firebase 預設 bucket 與客戶端 `ELP_FIREBASE_BUCKET` 一致。Function 執行身分需可讀 Firestore 教材及 tombstone、讀取 bucket 物件，並能以 Google Cloud IAM 簽署身分呼叫 `iam.serviceAccounts.signBlob`。請以現有專案的服務帳號及最小權限驗證，再部署指定 Callable。[Google Cloud Storage 簽署方式](https://docs.cloud.google.com/storage/docs/access-control/signing-urls-with-helpers)
3. 以正式 Google owner 與已授權 reader，在 Web 和 iPhone 驗證登入、目錄子階層、先看得到雙語字幕及續播位置。播放一個未下載教材，確認 Storage GET 支援 HTTP Range 並回 `206`，客戶端能續播及拖曳到未緩衝位置。驗證同一教材的離線下載與斷線重開。未登入、其他 UID、墓碑教材及舊 SHA-256 都應拒絕簽發。
4. 用兩端驗證先後續播和同時播放衝突。測試串流到期後出現重試，重試取得新 URL 並回到最後保存的進度。驗證下載中離開教材頁及 App 重新開啟，並記錄 iOS 與 Android 實際的背景生命週期結果。

Chrome 實測涵蓋正式簽署、串流定位和同裝置續播。尚未直接量測瀏覽器媒體請求的 HTTP 206，也未驗證正式階段的雙裝置進度衝突、簽署到期與手機背景生命週期。

## 教材庫回饋修正（2026-12-01）

- 首頁與 Web 教材庫在手動同步或離線下載進行時顯示可讀的活動提示。同步 ViewModel 改為保留在登入工作階段，讓使用者離開同步頁後首頁仍可觀察進度。
- 教材列改為標題、下載日期與已知時長，以及檔案大小／字幕軌數／音軌數。雲端目錄教材在首次下載前標示「尚未下載」；下載完成後記錄下載時間。串流教材不會冒稱已有離線檔。
- 教材列表直接以本機字幕軌關聯資料計數；Emulator 整合測試涵蓋目錄同步後字幕軌數可見。播放器首次取得時長後將其保存在本機資料庫。
- Schema v22 新增下載時間，並從既有本機媒體資產回填；雲端目錄項目維持 nullable，避免把建立時間誤當下載時間。
- 本機 Widget／資料庫／Emulator 測試與完整 Flutter 驗收結果應以本次交付摘要為準；正式部署尚未執行。
