# ADR 決策與風險紀錄

狀態定義：`ACCEPTED` 已由產品需求/已知條件確認；`PROPOSED` 建議但尚需 Stage 1 審核；`OPEN` 需使用者或平台實測決定；`BLOCKED` 需要外部資源。禁止把 PROPOSED 視為功能已完成。

## 決策表
| ID | 狀態 | 決策/選項 | 為什麼 / 後續行動 |
|---|---|---|---|
| ADR-001 | ACCEPTED | Flutter 支援目標為 Android、iOS、macOS、Web | 使用者要求。Web 依 ADR-031 和 WP-17 驗收。 |
| ADR-002 | ACCEPTED | M4A/MP3 優先，雙語 SRT 逐句精聽 | 使用者要求 |
| ADR-003 | ACCEPTED | 同 App 帳號跨平台同步教材、字幕與進度 | 使用者要求 |
| ADR-004 | ACCEPTED | Mac iCloud 使用者自選資料夾，播放清單綁定 | 使用者要求 |
| ADR-005 | PROPOSED | Firebase Auth / Firestore / Storage 保留為候選 | macOS Core 與本機 Firestore／Storage 傳輸通過，Auth 卡在 Keychain entitlement。正式環境受 ADR-010／011／018 阻擋 |
| ADR-006 | ACCEPTED | 使用 Riverpod、Drift 與 just_audio 作既有架構基線；套件版本由 ADR-034 更新 | 目前解析為 Riverpod 3.5.0、Drift 2.35.4、just_audio 0.10.6；依賴版本與平台 build 證據見 ADR-034；單頁暫緩 go_router |
| ADR-007 | ACCEPTED | macOS 自選來源採唯讀授權 | grant 留在裝置，原始檔不經 app 寫入；sandbox 實測留 WP-11 |
| ADR-008 | ACCEPTED | Mac 是 MVP 自動 iCloud 入口，iOS 直接 folder scan 延後 | 產品範圍 §4 與 folder 規格 §3 |
| ADR-009 | ACCEPTED | SQLite 原子寫入與 durable outbox；先驗證 blob 再發佈 metadata | 依同步規格與 Firestore 交易限制；重試與部分失敗規則見下方 |
| ADR-010 | ACCEPTED（登入方式）／OPEN（正式環境驗收） | Google 與 Apple 透過 Firebase Auth 登入；Email／Password 保留供測試 | 依 WP-14 [登入補件](agent/wp-14-social-sign-in.md) 驗收平台設定、Firebase UID 及實機登入 |
| ADR-011 | OPEN | Firebase 所有權、費率預算、最大單檔限制 | 不能擅自建立付費資源 |
| ADR-012 | ACCEPTED | 以 canonical revision 和 session sequence 判斷進度寫入；落後版本保留候選 | 純 Dart 時序已測；伺服器交易及規則由 WP-08／09／13 驗證 |
| ADR-013 | ACCEPTED | WP-10 使用 `audio_service` 0.18.19 將 AudioEngine 狀態與系統媒體控制橋接；macOS 支援範圍限官方列出的 Now Playing/Control Center，不宣稱鎖定畫面控制 | Android/iOS 使用原生背景媒體服務配置；Android 暫停時維持 foreground service 以符合 Android 12+ 背景限制；平台 build 已核驗，真機控制列 smoke 尚待具備裝置 |
| ADR-014 | OPEN | 登出時保留／移除快取的產品選項 | 強制 UID 隔離與暫停舊 UID outbox；實際保留期限與磁碟政策待定 |
| ADR-015 | OPEN | 音訊外再支援 MP4 的里程碑 | 使用者主要使用音訊，影片之後擴充 |
| ADR-016 | OPEN | SRT encoding fallback 與語言偵測套件 | UTF-8 優先；需平台與授權評估 |
| ADR-017 | ACCEPTED（本機工具鏈及最低平台版本）／OPEN（發佈簽章與商店驗收） | Flutter/Dart 與四平台最低版本 | 使用者接受 iOS 15、macOS 12、Android API 24；Flutter 3.50.1 / Dart 3.14.0、Gradle 9.5.0 / AGP 9.3.1 / Kotlin 2.4.20 已完成本機四平台 build。發佈簽章、商店與真機登入仍需各自驗收，詳見 ADR-034 |

| ADR-018 | ACCEPTED（本機原生相依）／OPEN（商店發布） | FlutterFire Apple 發佈的套件管理方式採 Flutter Swift Package Manager；iOS/macOS 不再整合 CocoaPods | Flutter 3.50.1 對目前 Apple plugins 產生 `FlutterGeneratedPluginSwiftPackage`；iOS Simulator、iOS device（未簽章）及 macOS build 均通過。已移除舊 Pods build phases、Podfile、lockfile 與 xcconfig 引用。商店簽章與發布另行驗收。依據：[Flutter Swift Package Manager for app developers](https://docs.flutter.dev/packages-and-plugins/swift-package-manager/for-app-developers) |
| ADR-019 | OPEN | 媒體孤兒回收、跨裝置刪除保留期限 | 媒體回收與同步 tombstone retention 仍待 WP-08；書籤 cue 重定位已由 ADR-025 定義 |
| ADR-020 | ACCEPTED | WP-02 以 owner namespace 隔離本機 DB/媒體；媒體按 SHA-256 去重，教材只對相同來源鍵與內容雜湊冪等 | 保留不同來源的獨立 materialId；來源鍵不得含原始路徑。孤兒媒體回收沿用 ADR-019，待後續工作包處理 |
| ADR-021 | ACCEPTED | WP-03 SRT 配對以半開區間重疊判斷；有效重疊至少覆蓋較短 cue 的 25% | 依 T-SRT fixture 驗證多對一、一對多及邊界擦碰；保留門檻參數以便後續 fixture/產品決策調整 |
| ADR-022 | ACCEPTED | WP-04 透過 `AudioPlayerPort` 隔離 just_audio；audio_session 0.2.4 與 Android API 24 基線；iOS/Android 中斷暫停且不自動續播 | 使用者接受 Android API 24；Flutter 3.50.1 Android Debug APK 實際 build 通過。speech session 與事件依套件文件；loop 用原生 clip + LoopMode.one。真機精度仍待驗 |
| ADR-023 | ACCEPTED | WP-05 LearningSession 綁定一個教材；replay 保留揭露，換 cue 重設遮蔽；句循環由獨立命令控制 | 對應精聽狀態機；無翻譯仍允許揭露並提示；跨教材 snapshot 不得誤操作播放器。T-LEARN-01..05 自動測試 |
| ADR-024 | ACCEPTED | WP-06 一般字幕模式為 session 呈現狀態；字幕軌/offset 透過 repository 持久化 | 視窗測試證明切換不 Seek，播放進度保持；詳見 WP-06 handoff |
| ADR-025 | ACCEPTED | WP-07 本機書籤保存不可變 cue anchor snapshot；字幕變更依文字與時間重定位，無唯一匹配時保留未定位 | WP-07 SQLite v2→v3 migration、重開 DB、subtitle revision relocation、ambiguous 與 account isolation tests |
| ADR-026 | PROPOSED | WP-08 以 profile-scoped SQLite outbox + 注入式 Auth/Cloud transport；demo Firebase Emulator 驗證 Rules | 本機 transaction、fake transport 與三組 Emulator Rules 測試通過；FlutterFire 正式接線受 ADR-010/011/017/018 阻擋，SHA-256 read-back 成本未核定 |
| ADR-027 | ACCEPTED | WP-09 本機 canonical/checkpoint/conflict 與進度 outbox 落 SQLite；雲端交易僅經 ProgressSyncTransport；播放器從帳號本機 resume checkpoint 恢復，優先保留尚未同步的本機位置 | SQLite v4→v5 migration、fake receipt/revision/sequence/衝突測試、續播 UI 與自動派送見 ADR-036；真實 Firestore transaction 與雙裝置仍待驗 |
| ADR-028 | ACCEPTED（本機及 App 分類同步設計） | WP-12 完整 scan + account-scoped playlist/source catalog；唯一缺席舊路徑與相同 SHA-256 才視為 rename；缺席不刪教材或收藏 | Drift v5→v6 migration、晚到 SRT、唯一/歧義 rename、掃描錯誤、來源移除與收藏保留測試；分類樹與教材管理使用 SQLite v9 及 UID 專屬 Firestore metadata，正式驗收待發布 |
| ADR-029 | ACCEPTED（本機驗收）／OPEN（遠端發佈） | WP-14 透過 Firebase REST 與 Callable 接入既有同步契約，採測試帳號及手動同步 | 兩個 Emulator 客戶端與 macOS Release 證據見 [WP-14 Firebase 交棒](agent/wp-14-firebase-handoff.md)。正式 Auth、用量及發佈仍依 ADR-010／011／014／017／018 追蹤 |
| ADR-031 | ACCEPTED（平台與方向）／OPEN（相容性、發布） | Web 為第四個正式支援平台，採 Drift WasmDatabase、瀏覽器私有儲存與 Google Web OAuth | 設立 WP-17。瀏覽器矩陣、部署選項與實際登入／同步由 T-WEB-01..06 驗收。 |
| ADR-032 | ACCEPTED（bucket 與 UID 隔離）／OPEN（刪除參照清理、費用上限） | 專案 `english-learning-player-auth` 使用 `english-learning-player-auth.firebasestorage.app`（`us-east1`）；owner 可管理自身 assets/subtitles | Blaze 已由使用者連結。bucket 區域建立後不能變更。內容地址物件更新需保持 bytes checksum 與應用身分 metadata；owner delete 可能留下 Firestore metadata 指向的失效物件，App 刪除/GC 尚未實作。費用上限仍待設定。 |
| ADR-033 | ACCEPTED（裝置同意與執行時同步） | Firebase 教材同步由每裝置、專案與 UID 分別同意，選擇寫入 SQLite v8 | 首次登入詢問，成功同意後消費本機音檔與字幕佇列。程式暫停或關閉後於下次開啟繼續。接收端自動更新雲端清單與晚到字幕。 |
| ADR-034 | ACCEPTED（本機升級與建置基線） | Flutter、Dart、相依套件及原生工具鏈升級 | 依使用者同意的 iOS 15 / macOS 12 / Android API 24，升級至 Flutter 3.50.1 / Dart 3.14.0；主要依賴解析為 Riverpod 3.5.0、Drift 2.35.4、just_audio 0.10.6、audio_session 0.2.4、sqlite3 3.9.2。移除已 EOL 的 `sqlite3_flutter_libs`，改用 sqlite3 3.x 原生 assets。Android 對齊 Flutter 3.50 官方 Gradle 9.5.0 / AGP 9.3.1 / Kotlin 2.4.20 模板。`pub outdated` 顯示所有直接 runtime 依賴為最新可解析版本；測試套件及四個受相依約束的 transitives 尚有更新版本但目前不可解析。Analyze、194 tests（3 項 Emulator tests skipped）及 Android/iOS/macOS/Web build 通過。實機 `flutter run` 已自動簽章、安裝且 Runner process 存活，但 Flutter debugger attach 因 `Error executing osascript: -2` 未完成；Google 登入未測。未變更 Firebase 雲端資源。依據：[Flutter 3.50 release notes](https://docs.flutter.dev/release/release-notes/release-notes-3.50.0)、[Flutter supported platforms](https://docs.flutter.dev/reference/supported-platforms)、[Flutter built-in Kotlin migration](https://docs.flutter.dev/release/breaking-changes/migrate-to-built-in-kotlin/for-app-developers)、[sqlite3 3.0 upgrade notes](https://pub.dev/packages/sqlite3/changelog)、[sqlite3_flutter_libs package status](https://pub.dev/documentation/sqlite3_flutter_libs/latest/sqlite3_flutter_libs/)。 |
| ADR-035 | ACCEPTED（實作契約）／OPEN（Firebase Console 與正式部署） | `kuroneko_li` 使用獨立 Email/Password reader UID；受信任 Callable 只允許明確 allowlist 的 Google owner 建立 reader，並以伺服器 custom claim 指向 owner UID | reader 的 Firebase Auth UID 與本機 Drift profile 分開，雲端讀取路徑使用 claim 指向的 owner UID。Firestore/Storage 只允許 reader 讀取該 owner 資料，所有寫入只接受 owner 本人；進度 Callable 同樣拒絕 reader。`ELP_READONLY_OWNER_UID` 未填入已確認的 Google UID，provider 為使用者回報已啟用但尚未即時驗證，Rules/Functions 尚未部署，因此正式權限仍未生效。交棒與前置條件見 [WP-18 交棒](agent/wp-18-readonly-account-handoff.md)。 |
| ADR-036 | ACCEPTED | 首頁顯示最近播放教材與本機續播點；已同意雲端同步的帳號在前景背景循環派送進度 outbox。衝突以 canonical server revision 排序，舊 revision 保留候選供使用者決定 | 不用裝置時間或位置大小判勝負；連線時最後成功提交的 revision 是 canonical，離線/競爭寫入因 baseRevision 過期成為候選，使用者選擇後以新 revision 提交。同步/下載不對正在播放的 session seek。Firebase 真實兩裝置交錯測試待具備兩端登入環境。 |
| ADR-037 | ACCEPTED（視覺基線）／OPEN（發布驗收） | Editorial Reader v1.0 全平台共用 Theme、語意 Tokens、離線字型與共用元件 | 使用者已回報人工驗證完成；完整平台建置、無障礙、既有 T-FOLDER-08 及 Figma 同步仍待驗。見 [WP-22 交棒](agent/wp-22-editorial-handoff.md)。 |
| ADR-040 | ACCEPTED | WP-19 查詞快取以帳號本機 `dictionary_words` 作 SSOT；有效命中永久使用本機資料，不因 TTL 自動呼叫 API | API 只在 miss 或本機 JSON/DTO 損壞時回源並修復同一 SQLite row；`last_lookup_at_ms` 僅供最近讀取記錄。無新 schema、無記憶體資料副本、無雲端快取同步。來源更新需明確刷新能力，當前未提供。 |
| ADR-043 | ACCEPTED | 「立即同步」可返回設定頁；App 暫停或系統回收時，Android/iOS 以平台可恢復下載承接已授權媒體，回到前景後再通過身分/同意與完整性驗證入庫 | `background_downloader 9.6.6` Adapter：Android WorkManager、iOS background URLSession；原生 worker 僅寫入 App 私有暫存。保留 UID/同步同意、SHA-256、MIME、大小及 repository 發布檢查。OS 配額、網路與電量會影響排程；Android force-stop 與 iOS 使用者 force-quit 不保證續傳。真機生命週期驗收見 [WP-29 交棒](agent/wp-29-background-download-handoff.md)。 |
| ADR-044 | ACCEPTED（同步及播放方式）／OPEN（正式串流驗收） | 同步共同目錄、SRT 與進度；媒體用短效簽署 URL 串流，完整離線副本由使用者明確下載 | SQLite v20 用同一教材 ID 關聯雲端版本、進度及下載。Callable 從已驗證身分解析 owner，驗證當前音訊物件及刪除標記後，只簽發單一物件的 GET。詳見 [WP-30 交棒](agent/wp-30-on-demand-media-handoff.md)。 |

## Stage 1 決策細節（2026-11-10）

### ADR-005／006／010／011／017／018 — 版本與雲端閘門

- Riverpod 以 exact pin 與 lockfile 隨 bootstrap 交付。Drift、just_audio、FlutterFire 只在獨立 Spike 解析；個別模組在接線時再加入依賴。單頁先用 MaterialApp。版本、授權、實測與重跑步驟見 [WP-00／01 交棒](agent/wp-00-01-handoff.md)。
- Firebase Auth／Firestore／Storage 的 macOS 支援表列為 beta。正式 Storage 要 Blaze；即使有免費配額也須先核准專案、預算、單檔上限及區域。驗證先用本機 Emulator 與合成資料。本機 Auth Emulator 匿名登入在目前 debug app 的 Keychain 保存失敗（`SecItemAdd -34018`）。登入方式、具 Keychain Sharing 的有效簽章與帳號切換仍待驗。依據：[FlutterFire 平台表](https://firebase.google.com/docs/flutter/setup)、[Storage 計費要求](https://firebase.google.com/docs/storage/faqs-storage-changes-announced-sept-2024)。
- CocoaPods Spike 的 FlutterFire core 5.1.0 固定 Apple SDK 12.19.3。官方已在 2026 年 10 月停止以 CocoaPods 發佈新 Firebase 版本。正式方案需驗證 Flutter 3.32.2 的 SwiftPM 整合及三平台最低 OS；若須升級，另審 SDK、原生目標與回歸範圍。[Apple SDK 套件管理遷移](https://firebase.google.com/docs/ios/cocoapods-deprecation)。
- 後續依使用者核准升至 Flutter 3.50.1，生成的 iOS/macOS Swift package manifests 列出本機 Apple plugin dependencies；兩平台都以 SwiftPM build 通過。因此只移除 CocoaPods project integration，不改套件或最低部署版本。iOS custom AppDelegate 改用 `FlutterImplicitEngineDelegate` 並在 `Info.plist` 宣告 `FlutterSceneDelegate`，符合 Flutter 3.41+ UIScene 啟動流程；Simulator/device build 均通過。依據：[Flutter UIScene adoption](https://docs.flutter.dev/release/breaking-changes/uiscenedelegate)、[SwiftPM 移除 CocoaPods 步驟](https://docs.flutter.dev/packages-and-plugins/swift-package-manager/for-app-developers)。

### ADR-010 — Google／Apple 登入補件

- 依使用者指示採用 Google 與 Apple 作為 Firebase Auth 登入方式。Firebase UID 維持本機與雲端帳號邊界。App 依 Firebase 回傳的 UID 開啟教材庫；以 Email 合併本機資料或新增帳號連結入口需另行決策。
- Google 與 Apple 原生 Apple 平台維持 REST 憑據交換，Apple 使用隨機 nonce。Android Apple 採 Firebase SDK OAuth，由建置選項開啟，該建置最低 API 23。Google 外掛將 macOS 最低版本調至 10.15。平台配置與實機驗收見 [登入補件](agent/wp-14-social-sign-in.md)。

### ADR-007／008 — Mac 資料夾權限

- 透過使用者選擇的目錄建立 app-scoped、唯讀 bookmark。bookmark bytes、絕對來源路徑及 scan cursor 限於授權裝置與本機使用者範圍。同步資料只含 binding/playlist ID、來源類型與標籤。每次成功的 scope access 成對釋放，watch 取消、disconnect 或登出時結束 session。stale 嘗試安全更新，更新失敗要求重選。
- 原生端協調讀取並檢查解析後 URL 仍位於已授權根目錄，拒絕絕對路徑、穿越與越界 symlink。只將可讀且完整的檔案複製到 app staging，再由匯入層接手。待下載列為存在。掃描失敗不得推導來源缺失，完整掃描發現缺檔只標記來源狀態。watch 事件只觸發重掃。
- WP-11 驗證 sandboxed build 的 user-selected read-only 與 app-scope bookmark 能力、重啟還原、撤銷、移動及 placeholder。直接讀取 iCloud 私有系統路徑會越過使用者選擇的範圍。依據：[Apple App Sandbox](https://developer.apple.com/documentation/security/app-sandbox)、[Security-scoped URL 存取](https://developer.apple.com/documentation/foundation/url/startaccessingsecurityscopedresource())、[資料夾規格](07-icloud-folder-sync.md)。
- WP-11 原生 adapter 以 MethodChannel + EventChannel 實作；bookmark bytes 留在 UserDefaults app container，FSEvents 只發 invalidation，完整 inventory 由 NSFileCoordinator metadata-only scan 產生。stageFile 會拒絕路徑穿越/symlink，且只複製已下載的檔案到 app staging。官方 API 要求對 security-scoped URL 成對 start/stop access；metadata 掃描使用 immediately-available metadata-only 選項；bookmark stale 時嘗試安全 renew。[Apple URL/security scope](https://developer.apple.com/documentation/foundation/nsurl/)、[Bookmark resolving](https://developer.apple.com/documentation/foundation/url/init%28resolvingbookmarkdata%3Aoptions%3Arelativeto%3Abookmarkdataisstale%3A%29-3ic6f)、[NSFileCoordinator metadata option](https://developer.apple.com/documentation/foundation/nsfilecoordinator/readingoptions)、[FSEvents lifecycle](https://developer.apple.com/library/archive/documentation/Darwin/Conceptual/FSEvents_ProgGuide/UsingtheFSEventsFramework/UsingtheFSEventsFramework.html)。
- 證據：`flutter analyze` 與全量 103 tests PASS；iOS Simulator、Android APK、macOS Release builds PASS。`codesign -d --entitlements :-` 顯示 `com.apple.security.app-sandbox=true` 與 `com.apple.security.files.user-selected.read-only=true`。Flutter T-FOLDER-01..10 覆蓋取消、錯誤映射、部分下載、掃描 invalidation、解除及 panel UI。sandboxed Release app 的 Open Panel 已實際開啟並取消，未授權資料夾；首次 launch 狀態在修正後已實際確認顯示未連線。真實 bookmark 重啟恢復、撤銷/搬移、iCloud placeholder 與分發簽章仍 BLOCKED，需專用授權測試資料夾與 Developer ID 簽章前置條件。

### ADR-009／014／019 — 重送、媒體與帳號隔離

- 本機業務資料與 outbox 同一交易。每筆送出前以本機交易取得 lease；持久化 immutable `opId`、payload/hash、attempts、retry deadline 與可辨識錯誤類型。重啟可回收過期 lease。一次一個 owner/entity 的 in-flight 寫入，僅合併還未取得 lease 且從未送出的連續 checkpoint。伺服器已提交但本地未收到回覆時以原 opId 重送並讀取原結果。任何不同 payload 重用 opId 應回傳完整性錯誤。
- 初版重試策略以實際暫時失敗次數 n 計算延遲，從 `[cap/2, cap]` 取 jitter，`cap = min(60 s, 2^(n−1) s)`。限流指示可延後下次嘗試。離線暫停派送，等待復線再評估 deadline。暫時錯誤達 8 次進入待處理，使用者重試保留 opId 並重置重試計數。認證失效停至同 UID 恢復。拒絕存取、無效 payload、永久完整性問題進入待處理，需修復原因後重試。60 秒上限與 8 次門檻是 Stage 1 初始值，WP-08 以可注入 clock/RNG 驗證。暫時性錯誤、冪等性與退避依據 [Cloud Storage retry strategy](https://docs.cloud.google.com/storage/docs/retry-strategy)。
- 資產在同 UID 內按內容雜湊去重，遠端以穩定 assetId/object key 辨識；先確認遠端資產大小、類型與 SHA-256，再以交易發佈 ready metadata。物件已上傳而 metadata 失敗時重送同一操作並重新核對，下載驗證 hash 後才以原子移動發布本機檔。WP-08 驗證可落地的完整性檢查與 rules，不能只信任客戶端宣告的 hash。可下載狀態以服務端確認為準。
- App 以本機 profile/UID namespace 隔離 DB、媒體、provider scope、watcher 與 outbox。登出立即停用其讀取和傳輸，清除記憶體狀態，傳輸回覆須校驗當前帳號世代。離線 profile 以獨立 namespace 運作；匯入另一帳號須明確選擇。既有資料留在原 namespace，清理策略仍待定。理由是 [同步規格](06-cloud-sync.md) 的離線需求與 [Firestore 交易](https://firebase.google.com/docs/firestore/manage-data/transactions) 無法離線執行。

### ADR-020 — WP-02 本機匯入冪等與資產去重

- 每個 `AccountScope` 以 SHA-256(ownerId UTF-8) 產生路徑 namespace；資料庫仍保存原 ownerId 並以 owner 條件查詢。SQLite 資料表以 owner 複合主鍵／外鍵防止跨 owner 關聯；目前每個 owner 使用獨立 DB 檔和 app support 媒體目錄。
- 匯入來源鍵為選取來源路徑的 SHA-256，不保存原始來源路徑。相同 owner、來源鍵與檔案 SHA-256 再匯入時回傳既有教材；同 owner 相同 SHA-256 的二進位內容共用一筆 `media_assets` 與一個內容定址檔案。不同來源即使內容相同仍建立獨立 `materialId`，符合 [materialId 不等於檔案 hash 的契約](02-domain-models.md)，避免自動合併使用者的學習身分。
- 檔案先複製到 app support 暫存檔、串流計算 SHA-256，檢查非空及既有內容完整性後以 rename 發佈，再以 SQLite transaction 建立 asset/material/source 關聯。程序在檔案發佈後、資料庫提交前中止可能留下未引用檔案；回收延後至 ADR-019 所列清理工作，不在 WP-02 刪除未知引用狀態的檔案。
- macOS 手動選檔採 file selector 使用者明確選取的單次讀取；唯讀 entitlement 不代表持久 iCloud 資料夾授權或監看能力。bookmark、長期授權和資料夾掃描維持 ADR-007／WP-11 邊界。
- 驗證證據：`test/features/library/audio_import_test.dart` 覆蓋重開 DB、同來源重匯、跨來源同內容、跨帳號隔離、空／不支援檔案與來源串流中斷；三平台建置結果以本 WP 驗收摘要為準。

### ADR-021 — WP-03 字幕重疊匹配門檻

- 對齊使用音訊時間軸上的半開區間。不同 track 的 `offsetMs` 先套用，cue 序號不參與對應。只有重疊長度佔較短 cue 時長至少 25% 才建立關係；匹配結果按重疊毫秒降冪並穩定排序。相同中文 cue 可以連到多個英文 cue，單一英文 cue 也可以連到多個中文 cue。
- 選 25% 是 WP-03 的明確預設值：可剔除短暫邊界擦碰，同時讓跨句／合併字幕由較短一側完整覆蓋時成立。門檻在 `SubtitleAligner` 可設定；若真實教材 fixtures 顯示誤配，應在回歸測試中校正而非按序號 fallback。
- Unicode 檔名比較用 NFC；依賴 `unorm_dart 0.3.3`，pub.dev 列出 Dart/Flutter 及 Android/iOS/macOS 平台與 MIT license：[套件來源](https://pub.dev/packages/unorm_dart)。套件未引入 platform plugin。
- 驗證證據：`test/features/subtitles/subtitle_engine_test.dart` 測試兩英句對一中句、一英句對多中句、offset、重疊、相似 stem、歧義及 10,000 cue 定位；`subtitle_repository_test.dart` 驗證 manual 保護及 schema v1 升級。具體結果見 WP-03 handoff。

### ADR-022 — WP-04 AudioEngine 與中斷政策

- `AudioEngine` 維持 Stage 1 公開契約，adapter 僅透過注入式 `AudioPlayerPort` 使用 plugin。這讓 T-AUDIO 測試不載入原生 plugin，並保留後續平台替換邊界。播放器依賴固定為 `just_audio 0.10.6`、`audio_session 0.1.25`；0.1.25 符合 just_audio 相依範圍並保留 minSdk 21。官方套件文件列出平台支援與 clip/LoopMode API。[just_audio 0.10.6](https://pub.dev/packages/just_audio/versions/0.10.6)、[audio_session changelog](https://pub.dev/packages/audio_session/changelog)
- iOS/Android session 配置為 speech；中斷開始（含 duck）及耳機拔除都暫停，結束事件不自動恢復。選此策略是因精聽播放不應在系統中斷結束後未經使用者操作突然續播。macOS 中斷、背景與媒體鍵不由本 ADR 宣稱支援，交 WP-10 實測。
- 句循環用原生 clip + `LoopMode.one`，開啟/清除 loop 時恢復原本播放狀態；超出 loop 的 seek 與載入新音源會清除 clip。測試使用假 port 驗證命令順序與快照，不證明原生解碼器 ≤150ms 的邊界精度。真機裝置、三類媒體來源與誤差量測仍為 WP-10/WP-15 的必要驗證。
- 證據：套件版本由 `pubspec.lock` 固定。首輪 Android build 證實 audio_session 0.2.4 因 manifest minSdk 24 與專案 minSdk 21 衝突；改用 Android Gradle minSdk 19 的 0.1.25 後，三平台 debug build 均通過。官方 changelog 記錄 Android minSdk 變更，just_audio 0.10.6 支援此 audio_session 相依範圍。`test/features/audio/just_audio_adapter_test.dart` 覆蓋 T-AUDIO-01..08、競態、取消、中斷及快照。詳見 [WP-04 交棒](agent/wp-04-handoff.md)。

### ADR-023 — WP-05 LearningSession 狀態與 cue 操作

- `LearningSession` 綁定 owner/material 一致的英文軌、可選中文軌及其 AudioEngine；若 AudioEngine 切到不同 material，session 清空目前 cue 並拒絕 replay/loop/next/playCue。這避免播放器切換後舊字幕命令作用到新教材。
- 精聽揭露只允許 blind → English → bilingual。replay 不改 reveal phase；選取不同 cue 或 next cue 在 intensive 模式回到 blind，並清除不相符的現存 loop。句循環使用獨立 `setCueLoopEnabled` 命令；無中文 cue 時可進入 bilingualShown 並讓 View 顯示「未提供翻譯」，cue 空檔則不顯示此提示。
- cue 起點/終點採 `SubtitleSynchronizer` 的 positive offset 顯示延遲方向，換成音訊位置後 clamp 至媒體 duration；Original SRT cue 保持不變。對齊仍由 WP-03 `SubtitleAligner` 負責，不在本 WP 修改字幕契約。
- 證據：`test/features/learning/learning_session_test.dart` 覆蓋 T-LEARN-01..05、reveal 順序、缺失翻譯、換句重設、loop/replay、offset、播放 snapshot 與教材隔離；詳見 [WP-05 交棒](agent/wp-05-handoff.md)。

### ADR-025 — WP-07 書籤錨點與字幕修訂重定位

- 書籤保存 owner/material、track ID/revision、language tag、cue ID、原始 cue text 及套用字幕 offset 後的半開音訊時間區間。字幕重匯時保留原 anchor，不刪除、不以 cue 序號當定位條件。
- 重新定位先檢查同一 track ID、revision 與 cue ID。若版本已變，限制在目前已選且語言 family 相同的 track，先比較小寫、合併 whitespace 後的 cue text，再以 anchor/audio interval overlap 及中心距離排序。文字變動時只接受至少覆蓋較短 interval 50% 的時間重疊候選。
- 只有唯一最佳候選才能播放。最佳候選 overlap 與中心距離同分則標 ambiguous；找不到則標 missing。兩者都保留 bookmark 和原始 anchor，Favorites 不自動 seek，使用者可移除。此策略以避免錯播優先於猜測；修訂內容大幅改時且同時改寫文字可能需要使用者手動處理。
- 本機刪除只寫 `deleted_at_ms` tombstone；雲端 outbox、墓碑 retention/sweep 留待 WP-08，故本機收藏不因字幕更新或未定位而被刪除。
- 證據：`test/features/bookmarks/bookmark_repository_test.dart` 驗證 v2→v3 migration、DB 重開後保留並重定位到新 cue ID、account namespace 與 ambiguous/missing；Player widget tests 驗證收藏切換及 Favorites 從新 cue 開始播放。細節見 WP-07 handoff。

### ADR-026 — WP-08 outbox 與 Firebase Emulator 邊界
狀態：PROPOSED（Stage 2 可測實作；正式雲端接線未核准）

- WP-02 的 `materials.status` 僅允許 `localReady`，不重建既有表。schema v4 新增 `material_sync_state` 作 UI 狀態 overlay，以及 `(owner_id, op_id)` 唯一的 `sync_outbox`。匯入教材與 outbox、sync state 在同一 SQLite transaction 建立；v1/v2/v3 舊教材升級時也建立待同步操作。
- outbox payload 是版本化 canonical material metadata；其中只含教材/資產 ID、標題、SHA-256、位元組數及 MIME。App 私有相對路徑、授權 bookmark、原始路徑、登入 token、字幕全文不進雲端 payload 或日誌。asset object key 固定為 `users/{uid}/assets/{assetId}/{sha256}`，Firestore 路徑以 UID namespace 隔離。
- 新匯入只排入本地佇列；派送前必須同時存在相符 Auth UID 與明確的 `SyncConsentProvider` 同步授權。授權未開啟時保持 localReady/outbox pending，不上傳。
- `CloudSyncCoordinator` 僅接受 Auth UID 與 `AccountScope.ownerId` 完全相同的 session；上傳及每次 await 後重驗身分，帳號切換即暫停原 UID 操作。只有 Storage 回報的 SHA-256、大小、MIME 與預期 key 一致，且 asset/material metadata 發佈成功後才完成 outbox 並呈現 `cloudReady`。部分成功重送原 opId；暫時錯誤依 ADR-009 退避並於第 8 次進入待處理；同 UID 重新登入可續送，權限/資料錯誤須人工修復後以同一 opId 手動重試。
- 早期 Firebase Rules 的媒體上限為 100 MiB。依目前已核准的來源資料夾大小，ADR-041 統一調整至 200 MiB，加入 `video/webm`。Rules 限制 owner、欄位 allowlist、MIME、path/UID 關聯、媒體 size 與不可公開存取；Rules 不驗證實際內容 SHA-256。費率與正式 Rules 部署狀態仍需單獨驗證。
- Storage object 建立後不可覆寫。冪等 adapter 重送時先讀取既有 object，核對 UID path、大小、MIME 及實際位元 SHA-256；完全一致才可回傳既有 receipt，否則回 integrity error。這避免相同 assetId/key 被不同位元替換。
- 雲端 SHA-256 的「遠端驗證」必須由 transport 讀回物件並重算、或由經核准的可信後端計算。單靠 client metadata/custom metadata 是聲明值，不能作完整性證明；讀回會增加流量與費用。WP-08 只定義並以 Fake transport 驗證收據契約，尚未完成 FlutterFire adapter，因此不宣稱真實 Firebase Storage 上傳具 SHA-256 read-back 驗證。
- 本地 Node Rules tests 使用 `demo-english-learning-player`，透過 `firebase emulators:exec --only auth,firestore,storage` 執行合成資料；demo ID 使未模擬雲端服務呼叫失敗。這些測試不建立 Firebase 專案、不觸發計費，也不驗證 FlutterFire 原生登入。Auth provider、UID/profile mapping、macOS Keychain entitlement、Apple SDK 套件管理及部署最低 OS 沿用 ADR-005/010/017/018 未決狀態。
- 依據：[Firebase Emulator demo project](https://firebase.google.com/docs/emulator-suite/connect_firestore)、[Firestore Rules Emulator testing](https://firebase.google.com/docs/firestore/security/test-rules-emulator)、[Cloud Storage pricing transition](https://firebase.google.com/docs/storage/faqs-storage-changes-announced-sept-2024)。
- 證據：`test/core/sync/cloud_sync_coordinator_test.dart` 覆蓋成功、重送、認證暫停、UID 切換、權限拒絕、損壞媒體、8 次退避及重試；`test/firebase/rules.test.cjs` 在 Firestore/Storage Emulator 覆蓋 owner allow、anonymous/cross-UID/錯欄位 deny。見 [WP-08 交棒](agent/wp-08-handoff.md)。

### ADR-012 — 進度衝突與回復

1. 每個 `(UID, materialId)` 有 canonical revision，無紀錄為 0。每次播放工作階段建立 sessionId；sequence 依 `(UID, materialId, deviceId, sessionId)` 單調遞增。每筆 checkpoint 帶有當時確認的 `baseRevision`。
2. 提交時先讀 opId receipt，重送回傳既有結果。交易內讀取該 session 的 sequence high-water 與 canonical。sequence 已見過或較舊就忽略。baseRevision 等於 canonical 才接受並遞增 revision。否則保留該 session 最新候選及原 baseRevision。交易同時寫入結果 receipt、高水位與適用的 canonical／候選，避免併發與回覆遺失造成重複效果。
3. 離線 checkpoint 留在本機，候選確認後 outbox 可完成，候選仍可供使用者選擇。若使用者選定候選或保留目前位置，用畫面當時的 canonical revision 和候選識別提交明確的解決操作，交易檢查兩者仍有效後更新 canonical 並標記已解決的候選。任一版本已改變則重新呈現，保留其他候選。後續本機 checkpoint 可以承接同 session 自己剛確認的寫入；只可在產生新未送出操作時使用該 revision，不能借用別台裝置的新版本覆蓋衝突。
4. 裝置時鐘與播放位置大小都不能決定勝負，倒帶也能合法接受。進度的 server timestamp 用於呈現，遠端更新只影響下次開啟／明確續播選擇。依據：[時序測試](../test/unit/progress_policy_test.dart)、[Firestore 交易隔離](https://firebase.google.com/docs/firestore/transaction-data-contention)。WP-09／13 尚需驗證 receipt 重送、兩裝置併發、切帳號與播放中的 Seek 隔離。

### ADR-013 — WP-10 系統媒體控制

- 以 `audio_service` 0.18.19 的 `AudioHandler` 作為 OS media session adapter；handler 命令只呼叫現有 `AudioEngine`，不另建播放器或讓 UI 直接呼叫平台 plugin。教材 metadata 由 Player ViewModel 在成功載入後發布，handler 訂閱 engine snapshot 更新 playback state。
- `audio_service` 官方支援矩陣列出 Android、iOS、macOS；macOS 有 Now Playing / Control Center 媒體控制能力，沒有 Lock Screen control。選用直接 `audio_service` 是因其官方文件定位為可擴充的 background audio service；`just_audio_background` 文件將自身定位為較簡單的單播放器封裝，並建議需要更多服務控制時直接使用 `audio_service`。依據：[audio_service 支援矩陣](https://pub.dev/packages/audio_service)、[audio_service API](https://pub.dev/documentation/audio_service/latest/index.html)、[just_audio_background 文件](https://pub.dev/packages/just_audio_background)。
- 已在本專案 Flutter 3.32.2 / Dart 3.8.1 上由 `flutter pub get` 實際解析 `audio_service` 0.18.19；Dart handler 與 metadata/state 測試通過。Android Manifest 設定 media playback foreground service 與 media button receiver，iOS 設定 `UIBackgroundModes=audio`；不得推論這些 build 結果等同真機鎖屏/耳機 smoke。
- Android 設定 `androidStopForegroundOnPause: false` 以保持 Android 12+ 背景服務可恢復；`androidNotificationOngoing` 必須為 false。暫停時 OS 通知/foreground service 可能持續存在，使用者可透過 Stop 結束。此行為是 Android resume 相容性與通知持續時間的明確取捨。
- 啟動時若平台 service 初始化失敗，保留前景本機播放並使用 no-op media session；不得因此阻擋播放。macOS 只承諾官方列出的媒體中心控制能力，尚無 Mac 實機媒體鍵/背景實測。Android/iOS 真機 smoke 需在接上/準備測試裝置後補做。
- 證據：`test/features/audio/english_audio_handler_test.dart` 驗證系統 pause/seek/stop/speed 命令經 `AudioEngine` 執行及狀態/metadata 發布；Player widget tests 覆蓋教材載入後發布 metadata。`flutter analyze`、93 個 Flutter tests、iOS Simulator/macOS/Android APK build 均通過。Android/iOS 實際背景播放控制未測；Android build 有現用 NDK 26.3 與 plugin 建議 NDK 27.0 的 warning，但 APK 成功產出且本 WP 未更動 NDK。詳見 [WP-10 交棒](agent/wp-10-handoff.md)。

### ADR-027 — WP-09 進度持久化與播放器邊界
狀態：ACCEPTED（本機與 adapter 契約）；OPEN（正式 Firebase transaction）

- Drift schema 升至 v5，`playback_progress` 保存 owner/material 的本機 canonical；`progress_stream_state` 保存 device/session 下次 sequence 與該 session 自己確認的 revision；`progress_conflicts` 保存尚未解決候選；`progress_device_identity` 保存 profile-scoped 安裝 ID。新增表均帶 owner/material 外鍵，v4→v5 不修改教材或既有 material outbox。
- 進度操作共用 `sync_outbox` 冪等欄位，但以 `entity_type='progress'` 和 `writeProgress`／`resolveProgress` operation 分類。舊 WP-08 `SqliteSyncOutbox.claimNext` 明確只領取 `material`，避免進度 payload 進入媒體上傳 coordinator。payload 是版本化 JSON，保存 owner/material/device/session、position/state/sequence/baseRevision；媒體路徑不在進度文件。
- PlayerViewModel 將 AudioEngine snapshot 轉成純 Dart recorder 事件：本機週期 checkpoint 為 15 秒，並在 pause、seek 完成、教材切換與 ViewModel dispose 記錄。每次播放器開啟建立新 session；device ID 在 profile DB 持久化。正常開啟使用已合併的本機 canonical 位置；`initialCueId` 明確導航優先。遠端 snapshot merge 只改 repository，沒有播放器 seek callback，因此活動播放不會被遠端進度跳轉。
- 衝突候選選擇先原子建立 immutable `resolveProgress` outbox，payload 帶 `candidateId`、觀察到的 canonical revision 與選擇；本機 canonical/candidate 只有收到交易成功後才更新。過期 revision 的交易回覆須回傳當下 canonical 並保留候選，UI 重新載入後再選。舊的同 opId receipt 必須回傳同結果；相同 opId 不可用不同 hash。
- 本 WP 的 `ProgressSyncTransport` 是正式交易 adapter 契約；測試 fake 模擬 receipt、session high-water、revision 和 candidate 規則，不代表 Firebase 驗證。FlutterFire 正式 Apple/Core 設定仍受 ADR-005/010/011/017/018 阻擋，故真實 Firestore transactions、Rules 和兩實機競態列 BLOCKED，交由 WP-13/14 完成。
- WP-13 在 consent 檢查後、恢復佇列後、claim 後及套用 ack 前重新核對目前 UID。切帳號時已 claim 的操作進 `waitingForAuth`，保留 opId；同 UID 恢復後重送相同操作，由 receipt 避免重複效果。這是 client coordinator guard，不取代 transport 對已登入 UID 的綁定，也不證明遠端交易。
- 證據：`test/features/progress/progress_sync_test.dart` 覆蓋兩個獨立離線 profile 同 UID 交錯寫入、consent 中帳號切換不派送、提交後切帳號延後本機 ack 並以同 opId 回放、權限拒絕不重試。真實 Auth listener race、Firestore receipt、Rules 與雙實機仍 BLOCKED。
- 重試沿用 ADR-009 的 1 秒起始、指數 cap 60 秒及 `[cap/2, cap]` jitter；8 次暫時錯誤後 `needsAttention`，同 opId 重試。無同 UID 身分時等待認證；同步未同意時不 claim/outbox 不變。權限錯誤進 `needsAttention`。
- 驗證：`test/features/progress/progress_sync_test.dart` 覆蓋 11 項 local/fake transaction 邊界；`test/features/player/player_page_test.dart` 覆蓋 canonical resume 與 cue seek checkpoint。正式跨裝置交錯與 Firestore atomicity 尚無實際服務證據。

### ADR-028 — WP-12 資料夾重整與本機清單
狀態：ACCEPTED（本機重整及 App 分類同步設計）。正式部署與真機收送待驗。

- `FolderAccessGateway.scan` 必須成功回傳完整 inventory 後，才把已知來源標為本輪缺席；scan 失敗不變更來源存在狀態。pendingDownload 代表存在。只有成功 staging 的音訊會建立新 material；來源檔案唯讀，私有 media copy 與 WP-02 source hash/outbox 路徑重用。
- 每個 account DB 保存 `playlists`、`playlist_entries` 與 `folder_source_entries`。相對來源路徑只限本機帳號資料庫，不進同步 payload。缺席只更新本機來源目錄，不刪教材、playlist entry、bookmark 或 progress。
- rename 的可測判定是同 binding 下，唯一缺席的舊來源具有相同 SHA-256；命中時新路徑沿用舊 materialId。若候選不唯一則保留新教材，遵守 ADR-020 的不同來源不得自動合併。這不保證識別內容改變的 rename；檔案資源識別子尚未由 `FolderEntry` 提供。
- subtitle 每輪使用 WP-03 `SubtitleFilenameMatcher`。歧義不自動匯入；已選 manual track 的 sourceName 優先；late subtitle 在之後完整掃描時匯入。相同來源名及原始 bytes 的 track 不重複建立。
- Schema v6 新表只加本機清單/來源目錄，v5→v6 不改舊教材/收藏；migration 測試建立含舊 material 的 v5 情境後升級確認資料仍在。
- WP-12 初版的 `SqliteSyncOutbox.claimNext` 只派送 `entity_type='material'`，`CloudSyncCoordinator` 也只發布 material/asset；因此 playlist 和 folder binding 的 remote metadata 尚未送出。WP-12 不建立未被 transport 消費的孤兒 outbox 操作，也未連雲端/付費服務。App 分類的後續補件見下方。
- 使用者已指定將遠端 playlist/folder metadata 記為後續整合項；該項不屬於 WP-13 的進度衝突/帳號隔離範圍。後續整合須先核准 metadata schema、Rules 與 transport，並保持本機 source path/bookmark 不外送。
- 目前延伸實作採用 SQLite v9 持久化待送異動，以及 Firestore UID 專屬欄位文件。使用者已要求同帳號同步 App 分類樹。衝突、刪除與發佈順序見 [同步規格第 8 節](06-cloud-sync.md#8-教材分類名稱與刪除同步)。
- 證據：`test/features/library/folder_import_reconciler_test.dart` 覆蓋 late SRT/重開 DB、playlist 與 material outbox、唯一 rename/刪來源保留收藏、歧義 rename 不合併、scan failure 保留狀態、pending download、v5→v6 migration。日期：2026-11-17。

### ADR-024 — WP-06 播放器 UI 狀態與資料存取邊界
狀態：ACCEPTED（WP-06 實作選擇）

- 一般字幕可見模式屬於單次 Player session 的呈現狀態，不寫入教材或跨裝置同步。使用者選取的字幕軌與 offset 是教材設定，沿用 WP-03 `MaterialRepository.saveSubtitleTrack` 持久化，並尊重 manual track 保護。
- `PlayerViewModel` 透過 `MaterialPlaybackLoader` 取出帳號範圍內教材的私有媒體副本與字幕，再呼叫 `AudioEngine` / `LearningSession`；UI 不直接操作資料庫、檔案或 just_audio。播放器準備失敗需呈現可重試錯誤。
- 變更字幕顯示不 seek；變更字幕軌只重建 LearningSession、不重載媒體，確保播放位置不被字幕設定重置。這保持 View → ViewModel → Repository / Service 邊界，也避免 UI 狀態進入 WP-09 跨裝置進度同步。
- 證據：`test/features/player/player_page_test.dart` 驗證點句只呼叫一次 cue replay、字幕可見模式切換保留 1800ms 播放位置，並在 320×700、1280×720、1.8 倍字體下無 Widget layout exception；`test/features/player/material_playback_service_test.dart` 驗證帳號限定的媒體解析與私有檔案載入。具體執行結果見 WP-06 handoff。
- 影響工作包：WP-06；沒有新增 schema 或 migration。未包含字幕目錄即時監看、播放進度持久化與跨裝置偏好同步。

### ADR-029 — WP-14 Firebase 同步接線

- 以 Firebase REST／Callable 串接 `SyncIdentityProvider`、`CloudSyncTransport` 與 `ProgressSyncTransport`，沿用目前 Flutter SDK、原生最低版本、SQLite schema 與 outbox。進度寫入由經驗證 UID 的 Callable 交易執行，Firestore 規則只允許客戶端讀取自己的 canonical。
- Email/Password 用於既有測試帳號。憑據與同步同意只存在記憶體。重開 App 會進入原離線帳號，Firebase 帳號需再次登入。App 目前以前景手動操作消費可重試佇列，網路恢復觸發、正式登入提供者與跨啟動身分保存仍待驗。
- macOS Release 實測登入、帳號隔離、下載與續播。demo Emulator 對相同 UID 驗證音訊與字幕原始資料、SHA-256、canonical 與衝突處理。遠端環境、簽章與 Gate C 仍需取得 [交棒所列條件](agent/wp-14-firebase-handoff.md)。

### ADR-030 — WP-16 字幕發布與持久化佇列

- 決定以選取字幕集合作為發布單位。字幕 Repository 在更新已選軌的 SQLite 交易內排入 `publishSubtitles`。工作儲存版本、教材 ID 與 payload hash，處理時從同 UID 的本機庫讀取當前軌道及原始 bytes。
- 沿用現有 `sync_outbox`。音檔先完成 `uploadMaterial`，字幕發布失敗仍保留音檔的 `cloudReady`。發布中的新選取另外排隊，同教材在有效 lease 期間只會有一筆字幕工作在處理。已選軌更新與 v6 → v7 補排都限本機來源教材，下載快取不發布。
- 佇列消費仍由既有的前景同步操作觸發。Firestore 路徑、manifest 格式、權限與 Storage SHA-256 驗證沿用 WP-16 已有契約。正式跨裝置與部署證據見 [WP-16 驗收紀錄](agent/wp-16-architecture-remediation.md)。

### ADR-031 — Web 第四平台

- 選用 Drift 官方 `WasmDatabase` 保持現有 SQLite schema、migration 與 Outbox。瀏覽器媒體由專用 adapter 保存，OPFS 優先，IndexedDB Blob 作為候選 fallback。帳號及 origin 隔離、配額、重新載入與多分頁行為須實測。依據：[Drift Web](https://drift.simonbinder.eu/platforms/web/)、[Storage Standard](https://storage.spec.whatwg.org/)。
- Google Web OAuth 採既有 Firebase 專案與 UID 契約，驗收 popup、redirect 需求和 HTTPS origin。COOP／COEP 的部署選擇須兼顧 Wasm 資料庫與 OAuth。現行方案、實作順序與證據門檻見 [WP-17](14-web-platform.md)。

### ADR-035 — Google writer 與獨立 `kuroneko_li` password reader

- `kuroneko_li` 是獨立 Firebase Auth 使用者，內部 alias 固定為 `kuroneko_li@english-learning-player-auth.firebaseapp.com`。登入 UID、本機資料庫與媒體副本都真正隔離；伺服器 custom claim `elpReadOnlyOwnerUid` 將 reader 對應到 Google owner UID。一般 Email/Password 使用者沒有該 claim，不會取得 owner 雲端資料。
- 只有 callable `provisionReadOnlyLogin` 能建立／更新此 reader。它要求呼叫者以 Google provider 登入，且 UID 必須符合部署參數 `ELP_READONLY_OWNER_UID`；一般使用者不能自行把帳號綁到任意 owner。App 的唯讀狀態用於停止本機 outbox 寫入，Firestore／Storage Rules 及 `syncProgress` Callable 才是安全邊界。
- Firestore、Storage Rules 只允許 reader 讀取 claim 指向的 owner 路徑；reader 及其他帳號不可建立、更新或刪除 owner 雲端資料。進度 Callable 依已驗證 custom claim 拒絕 reader。下載資料留在 reader Firebase UID 的本機 scope；`cloudUid` 只用於遠端讀取路徑及同步同意檢查。
- Username 映射到 `${username}@${project}.firebaseapp.com`。使用者透過 App 遮蔽密碼欄設定／登入。Firebase Email/Password provider 須啟用。Firebase 預設密碼最低長度為 6，但專案可另設較嚴政策；App／Callable 不硬編碼使用者測試密碼。測試帳號密碼由使用者自行保管，不寫入程式、文件、測試或日誌。
- 證據：[Firebase custom claims](https://firebase.google.com/docs/auth/admin/custom-claims) 說明 custom claims 只能由受信任 Admin 環境設定，適合角色／存取控制；[Firebase Rules 與 Auth](https://firebase.google.com/docs/rules/rules-and-auth) 說明 Security Rules 可使用驗證 UID 及 token claims；[Email/Password Auth](https://firebase.google.com/docs/auth/flutter/password-auth)。
- 正式前置條件：確認 Console 的 Email/Password 狀態、取得 Google owner UID 並部署 `ELP_READONLY_OWNER_UID`；Emulator 驗證通過後部署 callable、Firestore Rules、Storage Rules，再用 Google 與 reader 帳號驗證讀取、拒絕寫入、下載及本機隔離。使用者表示已啟用 Email/Password，但此工作環境尚未讀取 Console 狀態；雲端 Functions/Rules 未部署，故讀取能力目前未生效。

### ADR-037 — Editorial Reader 共用視覺基線 v1.0
狀態：ACCEPTED（視覺方向及人工驗證回報，非 release gate PASS）
- 2026-11-27 使用者選定方案 A，後續確認設計方向並回報人工驗證完成。採暖白/森林綠與 Ink 深色主題、三套內嵌 OFL 字型、ThemeExtension 與共用元件；不使用平台各自的品牌主題。
- 以 docs/15-editorial-design-system.md 及 tokens JSON 約束 Presentation；既有音訊、字幕、帳號和同步契約不變。新增的外觀偏好裝置本地持久化，既有字幕偏好保持相容。不增加後端依賴或變更雲端規則。
- 選擇 Flutter ThemeData 加語意 tokens，而非逐頁硬編碼或整套原生重寫。未來重大視覺變更需先獲使用者確認並更新文件與測試。
- WP-22 尚有既有 T-FOLDER-08、原生建置、完整無障礙及 Figma Phase 4 同步限制；詳見交棒文件，不宣告已可發布。

### ADR-038 — 播放紀錄沿用每教材最近 checkpoint
狀態：ACCEPTED（WP-23 實作契約）
- 背景：`playback_resume_state` 已按 `(owner_id, material_id)` 保存最近播放位置及 `last_played_at_ms`，但教材庫沒有播放紀錄入口。
- 選擇：先提供每份教材一筆的最近播放清單，按最近播放時間排序；點選時開啟播放器並自動從既有本機續播位置開始。這是可恢復的最近教材列表，不宣稱是每次播放事件的完整歷史。
- 證據與代價：可重用 WP-21 的本機與同步 checkpoint，無新增資料表、Firebase 文件或 migration。若未來需要每次播放事件、裝置來源或播放時長統計，需另立工作包新增事件模型及保留/同步政策。
- 同一 WP-23 另將所有字幕軌的語言 tag/來源檔名以單次批次查詢呈現在教材列；不載入字幕正文，不改字幕選軌及同步契約。
- 決策者：使用者請求；日期：2026-11-27。

### ADR-039 — WP-33 增量同步使用 Firestore 變更日誌
狀態：ACCEPTED；本機/Emulator 驗證完成，正式 Firestore Rules 與 8 個 journal Functions 已依使用者指示部署；App 發布與裝置端驗收未完成。
- 以 Firestore document triggers 觀察同步資料路徑的新增、更新及刪除；觸發器以 CloudEvent ID 冪等 append 僅含 entity key 的 change journal。四平台 REST client 以 journal cursor 拉取失效事件，再讀權威文件；不採 Snapshot Listener 或全域 monotonic revision。
- 日誌寫入在來源文件變更後異步進行，不與來源寫入原子。採 at-least-once/亂序假設、create-only 去重、durable local cursor 與低頻全量 reconciliation。游標只可在本機 entity apply 和 SQLite checkpoint 的同一 transaction 提交。觸發器涵蓋 CodePilot 直接 Firestore writes，Storage-only 成功不保證產生日誌，仍由 manifest retry/reconciliation 修復。
- 選擇依據：WP-33.0 Fake REST 10,000 教材完整 refresh 為 30,102 requests、20,000 個缺失逐份文件 GET、8.23 MB、11.12 秒；SQLite 全目錄替換 40,002 可見 SQL writes。這是合成 Fake 與本機 SQLite 數據，不代表正式 Firestore billing 或裝置效能。
- 新增 journal read rule、Functions 及 client protocol 已完成 Emulator 兼容驗證。`english-learning-player-auth` 已部署 Firestore Rules 與 8 個 WP-33 Functions，索引定義為空；未執行 backfill 或修改正式教材資料。後續回填、保留策略變更或其他正式資料寫入仍需另授權；舊客戶端繼續使用既有全量協定。
- 依據、方案矩陣、失效模式及 rollout gate 見 [WP-33 ADR](agent/wp-33-incremental-cloud-sync/ARCHITECTURE_DECISION.md)。

### ADR-039 — 單字多段原句與雲端回填
狀態：ACCEPTED（產品決策依據：使用者確認每個帳號只關心自己的字幕，且單字可保留多段原句）

- 背景：WP-20 初版只保存第一段 `original_context`。同一詞可能出現在同帳號多個 SRT cue；如果只在收藏當下擷取，字幕後匯入或雲端既有單句記錄都會漏掉其他例句。
- 選擇：收藏詳情聚合該 account scope 的全部英文字幕 cue；使用整詞比對，按既有 `SubtitleAligner` 的時間重疊與 offset 配對中文字幕，不依 SRT 序號配對。字幕匯入／更新/雲端下載會標記掃描版本，單字庫同步週期以冪等方式重掃。來源 SRT 及字幕 cue 仍只保存在其帳號範圍的本機資料庫，不新增雲端全文索引。
- 本機契約：schema v14 新增 `dictionary_word_contexts(owner_id, word, context_id, payload_json, pending, created_at_ms)`；context ID 對教材 ID、校正後音訊區間和正規化英文 cue 做 SHA-256。舊單字庫 JSON 的 `original_context` 保留供相容；詳情將 legacy snapshot 與新表合併去重。migration 只新增表、索引、掃描狀態及字幕變更 triggers，不改寫舊收藏。
- 雲端契約：既有 `users/{uid}/wordBank/{word}` 繼續承載單字及 legacy 單句。新增 `users/{uid}/wordContexts/{contextId}` 作 append-only context 文件，欄位固定為 schemaVersion、ownerId、word、contextId、payload；成功寫入後不更新或刪除。Rules 只允許 owner 建立自己的有效 context，owner／授權 reader 可讀，禁止 reader 寫入。同步收到舊版單句時將快照正規化匯入本機多段表，owner 可補寫；reader 僅本機保存讀取結果。
- 補回既有雲端資料：使用者登入同一 Google owner 並同意同步後，App 拉取現存 wordBank 收藏，再以該 owner 本機已匯入／下載的字幕 cue 比對所有收藏詞；新結果透過 append-only 文件傳回。這不會從 Firebase Storage 自動解析未下載字幕，也不會讓 `kuroneko_li` reader 寫入。至少要有一台可寫入的 owner 裝置具備相關字幕軌，才可回填缺失句子。
- 風險與替代方案：把 contexts 放入 wordBank payload 會使整詞文件變大，並將每句新增變成版本衝突；新增獨立文件使同步能以確定 ID 冪等追加，代價是需先部署新增 Rules，再更新客戶端。context 是收藏快照，不因原字幕日後移除而抹除；刪除單字不做遠端 context GC。
- 驗收證據：WP-24 自動測試覆蓋時間對齊、多句/去重、字幕晚到回填、DB 重開、schema v13→v14、owner scope、reader deny-write 和 Firebase Emulator 兩端同步。正式 Firebase 資料回填須在 Rules 部署和 App 更新後，由 owner 裝置執行同步；本次程式驗收不直接寫正式雲端。
- 決策者：使用者；日期：2026-11-27。

### ADR-040 — 本機資料權威與 Repository 收斂
狀態：ACCEPTED（依使用者 2026-11-27 指示）

- 每個帳號的 `LocalDatabase` 已是隔離的 Drift/SQLite profile；`dictionary_words` 位於該 DB，保存 API DTO JSON、首次快取時間與最近讀取時間。 Repository 應先讀這份資料，不另維護記憶體詞條副本。
- 有效 JSON/DTO 一旦命中就永久回傳本機快取，時間經過不會觸發 API。API 僅用於快取 miss 或無法解碼的 row；回源成功時在相同 DB key 覆寫。`last_lookup_at_ms` 是讀取記錄，不是過期判斷依據。`_inFlight` Future map 僅合併同 Repository 的同詞併發請求，不作資料快取。
- 選擇此行為符合「已查過就不再打 API」和離線可用；避免 TTL 造成不必要的網路請求。代價是伺服器日後更正詞條不會自動反映，未來如需更新須另加使用者明確刷新能力或經核准的快取清除流程，不可自行重新引入 TTL。
- 現有 `dictionary_words` schema 足夠，不需 migration。證據由 `test/features/dictionary/dictionary_repository_test.dart` 驗證：快取讀取、超過舊 TTL 時仍不回源、重建 Repository 後命中、損壞資料成功回源修復、API 失敗不建立假資料，以及同詞併發只打一個 API。
- 教材原始資料位於 `materials`，使用者改名、刪除、分類及父子階層以 `library_changes` 最新欄位版本為準。UI 與雲端目錄從同一套 `LibraryStructure` 規則產生顯示值。既有欄位版本與 op ID 仍用於同步競爭及確認。
- 教材、進度和單字庫的 UI 與同步由 Riverpod 注入同帳號 Repository。單字庫收藏與原句表在同一讀取交易中組合，切帳號時拒絕尚未開始的舊收藏命令。
- 最近一筆與最近列表都讀 `playback_resume_state` 的同一排序查詢。已確認的 `playback_progress` 與候選照既有 revision 契約處理。這些資料各自保存不同階段的播放位置。
- 現有 schema v15 足以表達上述契約。資料責任、實作範圍與驗收見 [WP-28 交棒](agent/wp-28-local-data-ssot.md)。

### ADR-041 — iCloud 資料夾媒體格式與上傳上限
狀態：ACCEPTED（依使用者要求同步 SRT 與音訊/影片，並確認納入影片）

- iCloud 資料夾掃描納入 M4A、MP3、WebM 與 SRT。未標語言且 stem 與音訊精確相同的單一 SRT，沿用既有內容偵測器辨識單語或雙語；多個候選仍保留歧義，不任意覆蓋手動字幕。
- WebM 以 `video/webm` 作為媒體 asset 同步格式；本機 `media_assets` schema v15 migration 保留舊素材與外鍵。這只承諾匯入、上傳、下載與帳號私有保存，不承諾影片畫面播放。
- Firebase Storage/Firestore Rules 與客戶端統一單檔上限 200 MiB，足以容納目前已盤點的來源檔。大於上限者不得自動上傳；瀏覽器 multipart 會在記憶體暫存單一資產，後續若放大上限須先改為分段/可續傳並做記憶體驗收。
- 驗收依據：WP-12 folder reconciler SRT/WebM tests、schema v14→v15 migration test、雲端下載測試及 Rules Emulator。正式 Firebase Rules 必須部署後新 App 才能將 WebM / 100 MiB 以上音訊送到正式專案。
- 決策者：使用者；日期：2026-11-27。

### ADR-042 — iCloud 來源 SRT 全量同步與路徑衝突
狀態：ACCEPTED（使用者確認所有 SRT 都應同步，包含沒有配對影音者；2026-11-28）

- 選擇：每份可讀來源 SRT 都保存為獨立 `StandaloneSubtitleFile`，不以字幕 parser 是否成功或 `SubtitleFilenameMatcher` 是否找到教材作為同步門檻。教材字幕軌仍按既有 WP-03/WP-16 契約管理；獨立檔案用來完整保留來源 SRT 和相對路徑，避免 68 份未配對字幕遺漏。
- 本機資料契約：schema v16 新增 owner-scoped `standalone_subtitle_files`，stable ID 由 account scope、binding ID 和相對路徑導出；每份記錄保存原始 bytes、SHA-256、revision、建立/更新時間。相同 path+bytes 重掃冪等；內容變更遞增 revision 並在同一交易排入 outbox。v15→v16 只新增表和索引，不改動舊教材/字幕/媒體。
- 遠端契約：Firestore 文件 `users/{uid}/standaloneSubtitleFiles/{fileId}` 保存 binding、原始相對路徑、revision/時間、SHA-256 與 Storage path；二進位放 `users/{uid}/subtitles/standalone-{fileId}/{sha256}`。客戶端讀回驗 hash，Rules 限定 owner 寫入及 owner/授權 reader 讀取，禁止刪除；Storage object 內容定址及不可刪除。無同步同意時不讀寫雲端。
- （2026-12-06 使用者明確改定）同一 binding + 相對路徑的本機 iCloud SRT 是權威版本；來源端即使發現遠端 revision 較高，也保留本機 bytes 並以高於遠端的 revision 重送。Firebase document 仍以 `updateTime` 前置條件避免競爭靜默覆寫；競爭後依本機內容重試。非來源接收端以遠端版本更新。來源資料夾刪檔不刪除遠端 SRT，避免未有刪除墓碑契約時破壞其他裝置資料。
- 上限：單一 SRT 2 MiB；超過上限保留來源檔與本機錯誤，不自動送 Storage。這與既有教材字幕 track 限制一致；大檔支援需另行設計分段傳輸及費用/資源限制。
- 驗收證據：`folder_import_reconciler_test.dart` 覆蓋巢狀未配對/格式異常 SRT 保留及重掃冪等；standalone repository 測試覆蓋 path、revision、owner scope；schema v15→v16 測試保留舊教材；Firebase Rules Emulator 驗證巢狀路徑、owner/read-only 權限、非法路徑、刪除拒絕；Firebase Emulator transport 驗證 Storage 上傳、Firestore 發佈及另一端原始 bytes/path 恢復。2026-12-06 已獨立於 App 直接鏡像 Mac iCloud 來源，並確認五個 Catalog Projector 自動投影來源文件，帳號快照與 Sync State revision/high-water 一致；實際數量、雜湊與檔案範圍見 [WP-33.13](agent/wp-33-incremental-cloud-sync/WP-33.13.md)。不同裝置 App 端實際登入拉取仍待使用者操作確認，不以 Mac/Firebase read-back 推定。
- 決策者：使用者；日期：2026-11-28。

### ADR-043 — 手動同步返回與 OS 背景下載
狀態：ACCEPTED（使用者要求 Android/iOS 在系統暫停或終止 App 後盡可能繼續下載；實作由 WP-29 追蹤）

- 帳號頁的返回不應被網路工作鎖住。同步開始後保留 ViewModel 至動作結束，讓 route pop 不會 dispose 正在執行的同步；本機 outbox 是重啟後恢復的唯一工作來源，不在記憶體內當 SSOT。
- Android/iOS 使用 `background_downloader 9.6.6` 作為原生傳輸 Adapter：Android 持久 WorkManager + `TransferHint.largeFile`，iOS background URLSession。Dart 的 `CloudMaterialDownloadService` 保留身分/同意檢查、路徑驗證、hash/MIME/大小驗證及 MediaStore 原子發布；Adapter 只寫入 app-private staging file。
- Flutter 初始化不自動重排所有孤兒任務；下載服務先通過目前 UID 與裝置同意檢查，然後以 UID/material/hash stable task ID 取得或啟動工作。退出帳號或撤回同意時按雲端 UID group 取消工作。系統完成下載而 App 尚未恢復時，檔案留在私有暫存；App 下次同步才驗證並發布到教材資料庫。
- 插件序列化工作參數時會在 App 私有持久工作記錄中保存下載 request 的短效 Firebase ID token，因為 OS 需要帶授權 header 的可恢復請求；不存 refresh token、不記錄 token。已知風險是短效 bearer token 在裝置本機 App 沙盒中可讀；安全審查需確認平台 at-rest protection、token 有效期、owner-scoped path 和登出/撤權取消。若未來要避免此風險，需由伺服器提供受限、短效且可撤銷的下載票據再另行設計，不可改成公開 Firebase download token。
- 不得讓原生 worker 接收未驗證的絕對檔案路徑、略過 Firebase Auth/裝置同意、跨 UID 發布暫存檔或直接改寫 UI 專用資料。WP-29 測試重複重接、App 重啟、帳號切換、撤回同意、網路中斷、hash 不符、失敗重試與取消。iOS force-quit、Android force-stop 以及 OS 配額/資源回收都不承諾傳輸繼續。
- 官方依據：[Android WorkManager 長時間工作](https://developer.android.com/develop/background-work/background-tasks/persistent/how-to/long-running)、[Apple Background URLSession](https://developer.apple.com/documentation/foundation/urlsessionconfiguration/background%28withidentifier%3A%29)、[Apple 背景下載](https://developer.apple.com/documentation/foundation/downloading-files-in-the-background)、[Apple BGProcessingTask](https://developer.apple.com/documentation/backgroundtasks/bgprocessingtask)。
- 決策者：使用者；日期：2026-11-28。

### ADR-044 — 教材目錄與按需媒體

- 打開同步的接收裝置先保存目錄和子資料夾歸屬，再同步原始 SRT、教材字幕軌與 canonical 進度。App 透過帳號範圍的 Drift 查詢呈現。單檔更新沿用教材 ID、資料夾、既有進度與收藏。
- 續播進度沿用伺服器 revision 處理衝突。正式專案確認 `syncProgress` 位於 `us-central1`，客戶端未提供自訂區域時使用此區域。
- 串流 Callable 驗證 Firebase ID token 與唯讀 claim，伺服器從同一個 Firestore 唯讀交易檢查刪除標記、教材和音檔資產，再簽一小時的單物件 Google Cloud Storage V4 GET URL。原生與 Web 沿用 AudioEngine。URL 只在記憶體中使用；已發出的 URL 在時限內仍可使用。播放器遇到串流錯誤時可從保存的位置重試並取得新 URL。[Google Cloud Storage 簽署 URL](https://docs.cloud.google.com/storage/docs/access-control/signed-urls)
- 已發布清單和媒體版本分開。線上有新版時串流目前版本；未更新的離線裝置仍可播放當時保存的版本。手動下載檢查 SHA-256、大小、MIME、UID、同意和當前資產，成功才切換本機參照。保留已下載副本，並重接明確選擇、版本仍有效的未完成下載。

### ADR-045 — Player UI/UX V2 P0：共用播放工作區
- 決策：三 Tab 共享同一 PlayerViewModel / AudioEngine / PlaybackControls，重用 LearningNotesPage；完整教材仍保留。一般切換及點擊本句教材不自動暫停，不引入額外音訊生命週期。
- 四類本句入口均依已驗證 occurrence；底線保留 vocabulary/expression 以避免 grammar/sentenceAnalysis 大範圍重疊；文法／長難句透過本句選單直接開啟。定位使用已存在的驗證與 seek，不改資料契約。
- 視覺：正文全寬、操作列置頂、次要篩選收合、35% 跟隨錨點，既有色彩字型 tokens 不變。
- 風險：Widget/Golden 合成資料與 JS Build 不等同真實 Firebase、Safari/Chrome 或原生實機驗收；Wasm 仍有 flutter_tts 4.2.5 既有 interop 警告。P0 不包含雙欄、播放器收合與額外播放偏好。
- 證據：[WP-32.6.1 交棒](agent/wp-32.6.1-player-workspace-p0-handoff.md)。

### WP-32.6.3 決策 — Contextual Learning 狀態隔離
- Modal sheet 獨立於 lazy transcript；不得用 inline expansion 改變字幕列高。使用可調整高度 55/72/95% 與既有 Editorial 元件。
- 自動 resume 為單次暫停權限，遇到無效 session、外部播放、明確 transport、帳號/教材/索引變更或 lifecycle exit 即撤銷，安全優先於恢復。只有經 validated occurrence 授權的明確原文定位可以 seek。正常關閉恢復原播放與 follow；手動 browsing 保留原 offset。
- 原音/TTS 先停止再 resume；使用既有進度與 clip 防污染契約。Level 3 不預設隨播放捲動。無資料契約或 Firebase 變更。
- Chromium 隔離 fixture 真實操作及 geometry PASS，不等於實體 iPhone Safari、Firebase 真實媒體、系統 TTS 或硬體媒體鍵驗收。參考 [QA](agent/wp-32.6.3-visual-qa/README.md)。

### WP-32.6.4 決策 — 閱讀優先的局部間距與固定 transport
- 語言偏好移到 AppBar，三主 Tab 不隱藏（除明確沉浸模式）；進階播放設定移至 overlay，保留精聽的必要 reveal/exit 控制。
- 不以縮小字級、固定字幕列高或小於 44px 的主要觸控區換取高度；接受 90px transport 未達 84px 理想值，閱讀區實測 72.3%。局部 token 不重設全域 Editorial 48px。
- 真實 Chromium fixture 不等於 iPhone 真機、原生 TTS 或完整無障礙驗收。獨立教材重構未提交，四項獨立 Golden 不符，不能宣告整套回歸 PASS；不得混合部署或提交未確認變更。
- Mac 曾因磁碟不足中斷第三輪編譯，清理本專案超過三天的可再生 .dart_tool/flutter_build 子目錄後成功重試；未動原始碼、教材或 DB。詳見 [QA](agent/wp-32.6.4-workspace-qa/README.md)。

## 風險清單
| 風險 | 嚴重度 | 失敗形態 | 降低方式 / 檢驗 |
|---|---|---|---|
| R-01 macOS/iOS/iCloud 權限 | High | 無法重啟授權、App Store sandbox 不可訪問 | Swift Gateway Spike、signed app 測試、授權撤銷測試 |
| R-02 Firebase rules | Critical | A 用戶讀取 B 媒體 | emulator deny-by-default tests、code review |
| R-03 離線合併 | High | 舊進度覆寫新、意外遠端 Seek | session/sequence 與 conflict tests |
| R-04 SRT 不等長/不對齊 | Medium | 字幕匹配錯誤 | 時間重疊+人工 override，fixture tests |
| R-05 Cloud Storage 費用 | High | 巨大檔案導致不可控傳輸費 | 按需下載、限制單檔、用量預算與使用者明確同意 |
| R-06 Apple 背景限制 | High | 誤宣稱即時同步 | UI 清楚顯示掃描條件，重新啟動補掃 |
| R-07 損壞的 iCloud placeholder | Medium | 將未下載檔誤判刪除 | pending download status + retry |
| R-08 外部套件版本變動 | Medium | Flutter 平台 build 壞掉 | lockfile、pin、三平台 spike |
| R-09 跨帳號殘留 | Critical | 舊用戶本機資料洩漏給新用戶 | UID namespace，登出隔離測試 |
| R-10 操作時序競爭 | High | 切媒體、seek、loop 時串流倒退 | generation token + cancel + fake clock |
| R-11 Web 本機儲存與 OAuth 相容性 | High | 分頁競態、配額耗盡、瀏覽器清除離線資料、彈窗受限 | 觀察 Wasm 儲存模式、驗證多分頁和配額失敗、依 browser matrix 驗收授權設定 |
| R-12 Editorial 發布驗收缺口 | High | 原生建置未確認、低磁碟空間、既有 T-FOLDER-08、未完整驗證無障礙；Web Wasm plugin 警告 | 保留原缺陷證據，獨立修復同步問題；騰出建置空間並逐平台重跑及人工確認，依 WP-22 交棒記錄，不自動豁免 |

## ADR 變更模板
```md
### ADR-XXX：標題
狀態：PROPOSED/ACCEPTED/REJECTED
背景/限制：
考慮選項：
選擇與證據：
替代方案成本：
資料遷移與回滾：
影響工作包：
決策者及日期：
```

## 當下外部前置條件
- 確認 Apple Xcode 環境、真機與開發者簽章權限。
- Firebase 專案所有權、Auth providers / Firestore / Storage / Rules、計費方案。
- iCloud 測試資料夾的明確使用者選取，不掃描未授權資料夾。
- 若缺任何一項，該項標 BLOCKED，其餘可測純 Dart 工作照常推進。

## WP-32 待決設計與風險（規劃提案，非已核准 ADR）

- Sidecar 為交換格式，App 以帳號 SQLite 為權威；schema migration 與 WP-31 合併時重審。
- Cue ID 僅來源內有效，使用版本化 anchors 與失效政策，禁止猜測定位。
- AI 生成可能出錯，須 schema、原文對齊及語意審查；CEFR 只為估計。
- 正式服務、獨立 AI 同意、預算與雲端規則另審；禁止自動部署或跨帳號重用私人教材。
- 視覺配置、payload 限制、遠端路徑為候選。詳見 [WP-32 規格](agent/wp-32-learning-content-spec.md)。

WP-32.2 實作紀錄：schema v19、四表及交易式指標已完成；本機重複匯入不回退，歷史版本需明確 activate。跨分支 schema 編號、遠端版本衝突、播放時 snapshot 效能仍待後續驗證。見 [WP-32.2 交棒](agent/wp-32.2-learning-persistence-handoff.md)。

WP-32.3 實作紀錄：採巢狀 material learningDocuments manifest 與 immutable Storage JSON；schema v20 持久化遠端 pending，保留現有 current pointer，空白裝置才選最新已驗證教材；正式 Rules 部署、實機與跨分支 migration 尚待驗證。見 [WP-32.3 交棒](agent/wp-32.3-learning-import-sync-handoff.md)。

WP-32.4 實作紀錄：沿用 Editorial Reader 單欄學習頁、既有字典與單字庫；原句與 AI 例句分離，歷史版本只預覽，精聽不揭露教材。即時 cue/版本跟隨及原音 clip 留 WP-32.6；四平台實機與完整無障礙審查仍待驗收。見 [WP-32.4 交棒](agent/wp-32.4-learning-notes-ui-handoff.md)。

WP-32.5 實作紀錄：Grammar/SentenceAnalysis 延伸 Learning Notes，手動 CEFR 精確等級與未分級篩選，不推斷使用者程度；AI 改寫、主幹及步驟僅解說，不能當定位證據。保持 schema v20；即時定位/原音與真實語意品質仍待後續。見 [WP-32.5 交棒](agent/wp-32.5-grammar-sentence-ui-handoff.md)。

WP-32.6：同來源原音預覽借用 AudioEngine，暫停正常 cue/進度紀錄並恢復 loop/位置；不改 media session OS command routing。四平台真機、鎖屏、WP-31 串流合併與專用高亮 Golden 待驗證。見 [WP-32.6 交棒](agent/wp-32.6-playback-integration-handoff.md)。

WP-32.7 實作：本機 CLI 與模型分離，以已審查 digest 明確核准，候選不提供時間或座標；不自動覆寫、不中斷其他有效檔案。真實私有教材、獨立人工品質與雲端檔案系統/長教材仍需驗收。見 [WP-32.7 交棒](agent/wp-32.7-codepilot-batch-handoff.md)。

WP-32.7.1 真實試行：長新聞標題佔用較多首屏；99 resolved highlight intervals / 14 cross-cue occurrences、原音 paused 恢復實機 PASS；循環恢復與原生 folder grant/watch、跨平台/OS controls 尚待真機驗收。隔離診斷 entrypoint 非產品功能。見 [WP-32.7.1](agent/wp-32.7.1-real-content-integration-handoff.md)。

WP-32.8：learner state 與 generated immutable revisions 分離，owner/material/item identity；無法唯一遷移保留待定位；單字收藏既有 word bank。CEFR 自選/估計非能力認證；個人狀態本機，未實作跨裝置同步；WP-31 合併重查 schema v21。詳見 [WP-32.8 交棒](agent/wp-32.8-personalized-learning-handoff.md)。

WP-32.8.1：直接重用純 Dart 編譯 JS，Python 管理檔案與審查，不維護第二套 parser。修正 JS integral number runtimeType parity；Python 拒絕 lexical float/duplicate keys。一般 ChatGPT 需 Python/Node、附件工具，不能保證所有對話可執行。優先 WP-32.10，暫緩 WP-32.9。詳見 [交棒](agent/wp-32.8.1-chatgpt-learning-kit-handoff.md)。

WP-32 與 WP-30/31 主線整合：schema v23，依實際表/欄位存在性補齊兩分支 v19–22 migration，保留既有資料及學習 outbox backfill；按需下載政策維持主線，不恢復全量音檔自動下載。學習同步置於字幕下載後；兩分支 v21/v22 模擬磁碟升級測試通過。

WP-32.3.1（使用者核准，取代 WP-32.3 遠端 immutable policy）：current 固定路徑，Owner 覆寫/刪除，Reader 唯讀。本機歷史保留，v24 觀察表支援刪除偵測；Storage/Firestore 無跨服務交易，驗 hash + conditional commit + retry，仍可能因競爭或永久中斷需要權威來源重發。舊遠端 hash path 不 fallback，舊 App 需升級。詳見 [交棒](agent/wp-32.3.1-mutable-learning-sync-handoff.md)。

WP-32.8.1 v1.1：生成 chunk 軟性預算，不因符合 Schema 的長句而拒絕整份 SRT；保留真正 schema/resource 安全限制。不確定長句避免整段文法解析。35 組 parity、503 regression PASS；詳見 WP-32.8.1 handoff。

### ADR-033：Clean Architecture V2 全堆疊重構（refactor/clean-architecture-v2）
狀態：ACCEPTED（已於分支 `refactor/clean-architecture-v2` 實作並驗證，待人工審查後合併/部署）
背景/限制：歷經 WP-16～WP-38 快速迭代後，出現 5 組循環依賴 SCC、82 處分層候選、`core/` 反向依賴 `features/`、V1/V2/V3 同步並存、`firebase-functions/` 根目錄混雜測試與 608 行 `index.cjs`，以及 `PlayerViewModel`／`SqliteMaterialRepository`／`FolderImportReconciler`／`LearningNotesPage`／`PlayerPage` 等大型類別。
已核准決策（7 項）：
1. 全堆疊範圍：涵蓋 Flutter 客戶端 `lib/`、Node 22 `firebase-functions/` 與 `test/`。
2. Sync V3 單軌收斂：移除 10 支未上線 V1/V2 客戶端檔案與 7 支 V1/V2 Cloud Functions 執行檔；保留 SQLite v36、作用中 `contentVNext`（`ELP_CONTENT_VNEXT_ENABLED`）與 V3 觸發器（`journalWordBankChange`、`journalWordContextChange`）。
3. Feature-First Clean MVVM（零 codegen）：維持 `--no-pub` 建置，不引入 `freezed`／`build_runner`／`riverpod_generator`。
4. 雙工作區並存並分層：`listening_edition` 拆為 `{domain, data, providers, presentation/{today,reader,practice,catalog,widgets}}`，保留 `ReaderPage` 與 `PlayerPage` 各自體驗與既有 `SharedPreferences` keys 相容。
5. Cloud Functions 零編譯分層：`firebase-functions/src/{auth,sync_v3,progress,newsroom,growth,media,explorer,content,shared}/`，測試移至 `test/firebase/`，一次性遷移腳本移至 `tool/migrations/sync_v3/`，`index.cjs` 精簡為 `<= 150` 行宣告式註冊表，零跨根路徑 `require`。
6. SOLID 拆分與雙層品質閘門：`SCC = 0`，拆分巨型類別與 View；保留 Phase 7 SHA-256 鎖定腳本與歷史 `baseline.json` 不變，新增非侵入式 `tool/architecture_strict_audit.py` 與 `docs/agent/architecture-health/baseline-v2.json`。
7. 安全節奏：獨立分支執行 6 Wave，未執行 `git push`、`firebase deploy` 或變更正式雲端資源。
已知既有差異與待人工驗證項目：
- Windows 環境下既有 macOS 基準 Golden 像素差異：`test/features/sync/sync_diagnostics_panel_test.dart`（3 項）、`test/features/learning_content/learning_notes_page_test.dart`（4 項）；未盲目覆寫 Golden 基準。
- `test/features/library/adaptive_app_shell_test.dart` 在 `main` 分支即因 Phase 2 調整 `MyWorkspace` 移除「單字庫」項目而過時，本次維持原狀並誠實揭露。
- Firebase Emulator 測試、macOS/iOS/Android 實機 QA 與正式雲端部署留待授權與環境備妥後執行。
決策者及日期：使用者批准／2026-12-27。
