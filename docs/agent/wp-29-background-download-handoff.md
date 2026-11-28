# WP-29 原生背景下載交棒

日期：2026-11-28
範圍：Android 與 iOS 的雲端媒體下載；不包含背景上傳、字幕檔傳輸、Mac/Web、UI redesign 或通知權限。

## 決策與實作

- `background_downloader 9.6.6` 在 Android 使用持久 WorkManager 工作，在 iOS 使用 background URLSession。採 `TransferHint.largeFile` / `allowPause`；不使用 Android UIDT 或前景服務，因此不增加通知權限、UIDT permission 或前景服務宣告。iOS deployment target 15 與 Android min API 24 已高於套件下限。
- Firebase Storage 的短效 ID token 只由目前登入 session 在每次工作重接時取得，傳給原生 task 的 Firebase 授權 header；不把 refresh token 放進 plugin 工作記錄。不得在 log 印 URL auth header、ID token 或 Firebase request。
- `CloudMaterialDownloadService` 仍先驗證帳號、owner UID、裝置同步同意、物件路徑、MIME、大小及 hash 格式。native task ID、task group 與 staging folder 按 owner/material/hash 穩定命名並雜湊 UID。只把檔案放進 app-private Application Support staging。
- App 恢復時 `getOrStart` 會接回同 ID 工作；如果原生 queue 中已不存在，會以目前有效 token 重排該項。已下載檔案經既有 MediaStore 做 SHA-256、byte length、MIME 驗證後才發布到帳號範圍資料庫。成功、hash/帳號錯誤及大小錯誤都會移除 staging file / plugin record。
- 初始化不重排所有 plugin DB 任務，避免帳號/同意未驗證就啟動工作。登出或關閉雲端同步會取消該 owner group；若 plugin cancellation API 出錯，登出仍可繼續，App 回前景後 UID/同意檢查會阻止本機入庫。

## 自動化驗收

- `test/features/sync/background_download_request_test.dart`：storage URL、穩定任務識別、ID token request header、跨 UID 路徑拒絕。
- `test/features/sync/cloud_material_download_test.dart`：通過 fake staging 實作資料入庫與清理；帳號切換、超出 manifest byte length 不會發布。
- 執行 `dart format --output=none --set-exit-if-changed .`、`flutter analyze`、`flutter test`。最後實際結果請依本文件更新下方驗收表。

## 平台限制

- OS 對一般系統暫停或回收 process 的行為可透過 Android WorkManager / iOS background URLSession 恢復，但網路、電量、工作配額、背景資源、重開機與 iOS 排程都由 OS 決定，不能保證即時完成。
- iOS 使用者在 App Switcher 強制結束會取消背景 URLSession 下載；Android 使用者 force-stop 會阻止工作直到手動重開。App 再次啟動後會由本機雲端目錄和穩定 task ID 重試。
- Android WorkManager 長任務可能受執行時限影響，`allowPause` 讓支援的下載可續接；不宣稱無限時前景執行。下載失敗/ID token 失效時，下次同步取得新 token 再重試。
- plugin 持久化的 task request 含短效 ID token header，存於 App 私有持久工作狀態；沒有 refresh token。這是新增的本機 token exposure surface，需納入安全審查；現階段依靠 OS App sandbox、Firebase 短效 token、owner-scoped Storage Rules 和登出/同意撤回取消。若安全審查不接受，應先設計 server-issued 短效下載票據，不能改用公開/長效 Storage download token。

## 驗收表

| 項目 | 狀態 | 證據/缺項 |
|---|---|---|
| 格式檢查 | PASS | `dart format --output=none --set-exit-if-changed .`；269 files，0 changed。 |
| Flutter Analyze | PASS | `flutter analyze`；No issues found。 |
| Flutter Test | PASS | `flutter test`；275 passed、4 skipped。另有既有 Drift 多資料庫 warning，未造成失敗。 |
| Android release build | PASS | `flutter build apk --release`；產生 `build/app/outputs/flutter-apk/app-release.apk`（76.5 MB）。Build 有既有 Kotlin Gradle Plugin 相容警告。 |
| iOS release build | PASS | `flutter build ios --release --no-codesign`；產生 `build/ios/iphoneos/Runner.app`（40.7 MB）。Build 有既有 flutter_tts 尚未支援 SwiftPM 警告。 |
| Android 真機 suspend / system kill | BLOCKED | Flutter 未偵測到 Android 裝置或 emulator。 |
| iPhone suspend / system kill / resume-to-import | BLOCKED | 已偵測連接的 iPhone；本輪未安裝、登入或觸發遠端下載，尚無真機生命週期證據。 |
| iOS force-quit / Android force-stop recovery | BLOCKED | 需使用者於各裝置依限制手動重開驗證。 |

## 下一步

1. Android 裝置或 emulator 上對已同意同步的測試教材開始下載，鎖屏/背景化並驗證工作完成或 resume；再手動 force-stop，確認下次啟動重新排程。
2. iPhone 上同步同一教材，背景化並等待 native transfer；讓 OS 終止後重開，確認 staging 被 hash 驗證後成為 local-ready；另測 App Switcher force-quit 後的預期取消與重開重試。
3. 安全審查 plugin 工作記錄對短效 Firebase ID token 的 at-rest exposure；在同意撤回 / 登出當下檢查 native task 已取消。
