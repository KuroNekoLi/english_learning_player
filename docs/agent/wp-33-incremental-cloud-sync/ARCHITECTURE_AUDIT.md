# WP-33.0 — Architecture Audit

日期：2026-12-04（Asia/Taipei）。Checkout 起始 branch `main`，HEAD `2a0d807`；開始前工作樹乾淨。已切換隔離分支 `codex/wp-33-incremental-cloud-sync`。可用磁碟 26 GiB（460 GiB volume，94% 使用）；checkout 約 11 GiB。

## 工具與驗證環境

- CodePilot Mac `hello` 成功，central trust 為 Full；但其五個核准專案不含本 ELP checkout，故 CodePilot 無法對本機專案做 graph/source 工作樹驗證。
- CodePilot workspace health：Node v26.5.0、Git 2.50.1、SQLite integrity `ok`。Docker CLI 28.4.0 存在但 daemon 不可用，固定 runner `ready=false`。本機有 Firebase CLI 14.4.0 及 `node_modules/.bin/firebase`；本次尚未啟動 Emulator。
- 不連正式 Firebase、不執行正式資料變更；Emulator/合成資料才可作測試輸入。
- Git remote 為使用者指定的 GitHub repository；本次只作唯讀參照，不 push。

## 現有路徑

1. `SyncLanding` 啟動每 5 秒 Timer；已啟用且 app 前景時呼叫 `FirebaseSyncViewModel.syncAutomatically`。每 2 分鐘才將 `refreshCatalog=true`；resumed、首次啟用會提前刷新。
2. 非目錄 tick 仍檢查 Word Bank、本地 media outbox 的 due 狀態及 canonical progress outbox；不必然做目錄 HTTP 查詢。
3. 目錄刷新由 ViewModel 防止同一 notifier 的並行 pass，建立 runtime 後依序執行 Word Bank、due media、Progress outbox，再呼叫 `FirebaseSyncRuntime.refresh()`。
4. Runtime 先 `FirebaseLibrarySync.pull()`（整個 `libraryChanges` collection），再 `FirebaseMaterialTransport.listMaterials()`（完整 `users/{uid}/materials` collection，REST pageSize 100），project 移除墓碑/套用改名後，呼叫 `replaceCloudCatalog()`。
5. Runtime 以 6 份併發逐份執行：`FirebaseSubtitleSync.download()`（查每教材 `subtitleTracks` manifests；同內容本機命中時不讀 Storage）、`FirebaseLearningSync.download()`（讀 `learningDocuments/current`；必要時下載/驗 SHA-256，且重新驗 manifest）、以及 `FirebaseProgressTransport.canonical()`（逐份 canonical 讀取）。之後拉取 standalone SRT collection。錯誤保留本機資料，讓下一輪重試。
6. `replaceCloudCatalog()` 目前在單一 SQLite transaction 中先清除該 owner 的 `cloud_material_catalog`，再逐教材確保 asset、upsert material/state、插入 catalog payload，最後清理不再出現的離線下載工作。使用者本機進度、收藏和 Library changes 另表保存。
7. 外部教材工具（CodePilot BBC pipeline）會直接發布 Storage/Firestore；字幕/learning manifests 各自位於教材子集合，不是材料目錄的子欄位。Learning current 是固定路徑可變內容，依 WP-32.3.1 驗證及 SQLite v24 observation table 管理。

## 同步頻率

檢查 `sync_landing.dart`：queue/media/progress poll 為 5 秒；catalog poll 為 2 分鐘。故目錄仍全量檢查但不應描述成每 5 秒全目錄刷新。前景活動期間理論上每小時最多 30 次 catalog refresh；請求數依教材及每個子同步集合而變。

## 已識別的設計約束

- Firestore transport 是跨平台 REST (`FirebaseHttp`)，不可將原生/Web Snapshot Listener 當成可直接替換 transport 的既成條件。
- `materials` 清單本身沒有可用的全域變更序號；materials、subtitleTracks、Learning current、standalone SRT、libraryChanges 和 progress 有不同寫入路徑。只增量讀 materials 會漏掉子集合更新。
- 目前 external publisher 未共用 App 的 Outbox/transaction，無法假設它會寫客戶端本機通知或變更日誌。
- Firestore 和 Storage 不是跨服務原子交易；WP-32.3.1 已以條件式 manifest 寫入、hash 驗證、本機 pending 和重試處理半完成 Learning 發布。
- 任何新 cursor 都必須在 delta 完整存入本機 transaction 後提交；帳號切換時依 scope 拒絕舊 cursor。
- 遠端素材更新不得觸發正在播放中的 seek；進度採既有 candidate/revision 契約，不可直接 LWW。

## 初步量測狀態

全套變更前 Flutter 測試：`flutter test --no-pub --reporter expanded` 完成，612 passed、5 skipped、0 failed。WP-33 SQLite 基準見 [BENCHMARK_BASELINE.md](BENCHMARK_BASELINE.md)。Emulator 端到端的請求/讀取計數尚未完成，不能聲稱現有雲端 read/request 絕對值。
