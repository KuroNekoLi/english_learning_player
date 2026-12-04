# Account Catalog Snapshot Architecture

狀態：WP-33.12 schema 與容量決策；後端 projector、儲存 fallback 和 client bootstrap 尚未實作。

## 資料來源與邊界

Snapshot 是 Firestore 原始資料的後端物化投影，包含遠端教材目錄及 manifests，不包含教材正文。Projector 來源是 `users/{uid}/materials`, `libraryChanges`, `materials/{id}/subtitleTracks`, `materials/{id}/learningDocuments/current` 與 `standaloneSubtitleFiles`。`progress`, `wordBank` 和 `wordContexts` 不屬於 Catalog Snapshot；播放進度會由獨立的 Sparse Progress Snapshot 提供。

Snapshot 必須具備一個帳號目錄 revision/high-water，並且在一個 Firebase Firestore document write 內發布。讀取端不需先列舉 materials、逐篇 list subtitleTracks、逐篇讀 Learning current 或 progress。超過工程門檻的帳號使用 Storage snapshot object 加 Firestore pointer；客戶端 `AccountSnapshotTransport.fetch()` 對外仍是一個 bootstrap operation，但 diagnostics 會分開記錄 Firestore pointer read、Storage GET、bytes 和後端投影成本。

Storage fallback 的 pointer 只指向已完整上傳並驗證的不可變 gzip JSON object；pointer 的 generation、revision、SHA-256、compressed/uncompressed length 與 `ready` 狀態由後端原子發布。Firestore 與 Storage 沒有跨服務原子交易，故新 object 上傳/驗證先完成，pointer 最後發布；未被 pointer 引用的物件可後續清理。此 fallback 尚未實作或驗證，不能當成已支援。

## 發布與一致性

以 `users/{uid}/snapshots/catalog` 為小帳號 Firestore snapshot。Snapshot、`syncV2/state` revision/high-water 和可套用 journal event 必須在同一個 Firestore transaction 發布；先後順序的 source commit 與 trigger projector commit 之間仍有可診斷的 eventual-consistency window。不得提前確認尚未完成投影的 sequence。Transaction 要冪等處理 duplicate triggers，避免舊 source event 覆蓋較新狀態，並對 tombstone 保留刪除 revision。

Snapshot 版本大小達 700 KiB 前切換至 Storage pointer，避免接近 Firestore 1 MiB 單文件硬限制。此門檻比文件上限保守，且對 1,000 篇合成帳號的 estimate 為 931,265 bytes。Firestore document size 必須按官方名稱、欄位名稱與 typed value 的 storage-size 規則計算；JSON bytes 和 gzip bytes 是不同指標，不能拿 gzip 長度替代 Firestore size。來源： [Firestore storage size calculations](https://firebase.google.com/docs/firestore/storage-size)、[Firestore quotas](https://firebase.google.com/docs/firestore/quotas)。

## 稽核成本

- Client Firestore document GET：1 document read；客戶端 REST request 數、依賴 Rules 的額外讀取及實際帳單分開記錄。
- 大帳號 pointer：1 Firestore document read + 1 Storage object GET + compressed bytes；projector server reads/writes、Storage object metadata/bytes 另記。
- Delta polling 的 sync state GET 與 delta event reads 不可算入 snapshot GET；若 Firestore query、index 或 Rules 存在額外讀取，列為額外成本。
- 對 source 每次觸發的 projector reads/writes 不可隱藏在「client 只有 1 read」之下。

## Filename 相容性

現有 `CloudMaterialMetadata` 只有 `title`，沒有獨立原始檔名欄位；不能由 title 推回副檔名或來源檔名。Snapshot 的 `sourceFileName` nullable：舊資料未提供時保留 null。向前相容的 client/source schema 需加 optional `sourceFileName`，本機 materials/outbox migration 只從可追溯的 import source 保存原名；不得回填 guessed value。Reader 必須容忍欄位缺失，舊 client 寫入也維持有效。

## 尚未完成

Backend projector + backfill、storage pointer fallback、SQLite snapshot transaction、progress sparse snapshot、Security Rules、Emulator retry/order/rules tests、跨平台 client transports、真機與容量導入量測都仍待後續 WP-33.13–33.16。
