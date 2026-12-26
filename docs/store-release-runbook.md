# ELP 四平台商店上架與外部主控台檢核手冊（Store Release Runbook）

本文件彙整 **ELP 英文日報** 完成 Phase 1–4 工程就緒後，僅需人類 Owner 於外部主控台（DNS、Firebase Console、Google Play Console、Apple Developer / App Store Connect）填入憑證與提交的步驟。

---

## 1. 自訂網域 `elp.kuroneki.uk` 與 Storage CORS

1. **Firebase Hosting 自訂網域**：
   - 前往 Firebase Console → `english-learning-player-auth` → Hosting → Add custom domain → `elp.kuroneki.uk`。
   - 依指示於 DNS（Cloudflare / Registrar）新增對應 `A` / `TXT` 驗證紀錄，等待 SSL 憑證簽發完成。
2. **Firebase Authentication Authorized Domains**：
   - Authentication → Settings → Authorized domains → 新增 `elp.kuroneki.uk`。
3. **Cloud Storage CORS（允許新網域直讀音訊與 Range Request）**：
   ```powershell
   gcloud.cmd storage buckets update gs://english-learning-player-auth.firebasestorage.app --cors-file=config/storage-cors.json
   ```
4. **Google Search Console**：
   - 驗證 `https://elp.kuroneki.uk`，提交 sitemap：`https://elp.kuroneki.uk/sitemap-originals.xml`。

---

## 2. Android（Google Play）上架清單

1. **建立正式 Upload Keystore**（絕不可提交至 Git）：
   - 複製 `android/key.properties.example` 為 `android/key.properties`（已 `.gitignore`），填入 `storeFile`、`storePassword`、`keyAlias`、`keyPassword`。
   - `android/app/build.gradle.kts` 偵測到 `android/key.properties` 時會自動切換為 release 簽章。
2. **更新 App Links 憑證指紋**：
   - 將 Google Play App Signing 的 SHA-256 指紋填入 `web/.well-known/assetlinks.json` 的 `sha256_cert_fingerprints`，重新發布 Hosting。
3. **建置正式 `.aab`**：
   ```powershell
   flutter build appbundle --release --dart-define=ELP_SYNC_V3=true --dart-define=ELP_FIREBASE_PROJECT=english-learning-player-auth
   ```
4. **Google Play Console 必填**：
   - 隱私權政策 URL：`https://elp.kuroneki.uk/privacy`
   - 帳號刪除說明與 App 內入口：已內建 `deleteUserAccountData`（位於 `我的` → `刪除帳號與個人資料`，以及原生 `帳號與同步` 頁）。
   - Data safety 表單：僅收集 User ID（Google/Apple 帳號識別），無廣告、無追蹤。
   - **12 位測試者 × 連續 14 天封閉測試**：可同步用來蒐集北極星指標（首次播放率、轉登入率、D1/D7 留存）。

---

## 3. iOS（App Store / TestFlight）上架清單

1. **Xcode 專案檢查（macOS 執行）**：
   - 確認 `ios/Runner/PrivacyInfo.xcprivacy` 已加入 `Runner` target 的 **Copy Bundle Resources**。
   - 確認 `ios/Runner/Runner.entitlements` 已啟用 `Sign in with Apple` 與 `Associated Domains: applinks:elp.kuroneki.uk`。
2. **更新 Universal Links Team ID**：
   - 將 Apple Developer Team ID 填入 `web/.well-known/apple-app-site-association`（取代 `REPLACE_TEAM_ID`），重新發布 Hosting。
3. **App Store Connect 必填**：
   - 隱私權政策 URL：`https://elp.kuroneki.uk/privacy`
   - 服務條款 URL：`https://elp.kuroneki.uk/terms`
   - Apple 5.1.1(v) 帳號刪除：已實作 App 內確認輸入 `DELETE` 後呼叫 `deleteUserAccountData` 永久刪除 `users/{uid}` Firestore、Storage 與 Firebase Auth 帳號。
   - 提交 TestFlight 並驗證 Sign in with Apple 正式登入、背景播放、離線快取與 Universal Links。

---

## 4. macOS（Mac App Store vs Signed & Notarized DMG）

- `macos/Runner/Release.entitlements` **目前保留 `com.apple.security.network.server`**：
  - 已確認為 `LoopbackMediaGateway`（本機 `127.0.0.1` 音訊串流代理）與 `google_desktop_oauth.dart`（系統瀏覽器 loopback PKCE 登入）所必須。
- 若採 **Developer ID 簽章＋Apple Notarization DMG** 發行：可直接保留此權限。
- 若提交 **Mac App Store**：須在 App Review Notes 中明確說明 `network.server` 僅綁定 `127.0.0.1` ephemeral port 供本機播放解密代理與 OAuth loopback 使用，不對外網開放任何監聽埠。
- 確認 `macos/Runner/PrivacyInfo.xcprivacy` 已納入 Xcode target resources。

---

## 5. 上線後安全強化（可選）

- Firebase App Check：於 Console 啟用 reCAPTCHA Enterprise（Web）、DeviceCheck/App Attest（iOS/macOS）、Play Integrity（Android），觀察監控期無誤後再將 Cloud Functions 環境變數 `ELP_PUBLIC_APP_CHECK_ENFORCED` 改為 `true`。
- 若日後每日活躍突破 1,000 DAU，再評估將 100% 原創 Podcast 音訊搬移至 Cloudflare R2 以壓低 egress 成本。
