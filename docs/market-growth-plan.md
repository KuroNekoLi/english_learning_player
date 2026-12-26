# ELP 市場化與四平台成長實作計畫（Market-Growth Plan）

- 建立日期：`2026-12-26`
- 基準 commit：`5b7e8d4`（`main`）
- 當前工作分支：`feat/market-growth-phase-1`
- 目的：讓任何接手本專案的工程師或 AI Agent，無須重新訪談，即可直接依本文件確認產品定位、版權邊界、分階段範圍與驗收指令並繼續推進。

> **發布安全原則（必須遵守）**
> 每個 Phase 嚴守「**開發分支 → 自動化測試與架構閘門 → 受保護 Debug 預覽頻道真人體驗 → 經 Owner 確認後再發布正式站**」。未經明確核准，不得直接發布 Firebase Hosting `live`、正式 `firebase-functions` 或變更正式 `firestore.rules`／`storage.rules`。

---

## 一、已對齊的 8 項產品與市場定案（Single Source of Truth）

| 決策維度 | 最終定案 |
| --- | --- |
| **1. 核心客群與唯一口碑點** | 台灣／繁中上班族與大學生；**「最順手、零廢話的 5 分鐘通勤英文日報」**——打開就聽、逐句精聽、點字秒懂、零廣告干擾、克制編輯部美學，區隔 VoiceTube 的雜亂與 Duolingo 的幼稚。 |
| **2. 正式品牌網域** | **`https://elp.kuroneki.uk`**（取代 `-auth.web.app`；統一承載 Web/PWA、動態 OG 分享連結、公開原創 SEO 頁、`/privacy`、`/terms`、iOS Universal Links 與 Android App Links）。 |
| **3. 內容與版權邊界** | 初期維持現行**真實新聞（BBC／YouTube 原音＋明確來源標註＋登入牆）＋每日 100% 原創情境 Podcast**；**免登入公開體驗（Guest Showcase）與公開 SEO 頁嚴格限定 100% ELP 原創內容（`kind === 'podcast' && analysis.voice === 'synthetic'`）**，絕不公開未授權第三方音訊或字幕。 |
| **4. 資訊架構與導覽重塑** | 主導覽由 5 頁精簡為 **4 頁：`今日`、`複習`、`節目庫`、`我的`**；`今日` 首屏頂部固定 **「▶ 一鍵連播今日 5 分鐘日報」** 與「今日到期複習 N 詞」；進階學法（30 秒／3 分鐘對照）與跨篇查句退至文章內／次層；**「單字庫」與「我的複習」合併為統一複習中心**。 |
| **5. 跨裝置記憶與習慣喚回** | 純 Dart **FSRS-5**（`Again/Hard/Good/Easy`、`desiredRetention = 0.90`）＋ Drift Schema `35 → 36` ＋ 沿用 **Sync V3** 跨裝置同步（append-only `reviewLogs` 搭配 UUID `logId` 冪等合併）；每日 5 分鐘微目標＋連續天數（每週 1 次自動通勤護盾）；喚回採 **iOS/Android 本機排程通勤提醒（零伺服器費）＋ Web/全用戶可選每日 5 分鐘電子報**。 |
| **6. 三合一自然獲客飛輪** | ① 站內「**30 秒盲聽挑戰連結＋編輯風學習成就圖卡（PNG）**」（Threads/IG/LINE 分享，朋友點開免登入即玩）<br>② **100% 原創 Podcast 公開 SEO 雙語片語頁**（接 Google 長尾搜尋）<br>③ **連續完成 5 天後的溫和商店五星好評引導（ASO）** |
| **7. 商業分層與成本護欄** | **慷慨免費＋深度解鎖（上線初期全體享「早鳥限時全解鎖」）**：免費永久可用今日完整 5 分鐘日報＋最新原創 Podcast＋近 3 天往期＋基礎 FSRS（50 詞上限）；Pro 解鎖無限往期、無限跨裝置 FSRS、無限離線預載與後續進階功能（跟讀錄音比對／AI 難句拆解／個人雲端教材空間）。搭配 Server-only `entitlements`、隱私安全漏斗埋點與 Firebase App Check（破千日活後再評估公開原創音訊切至 Cloudflare R2）。 |
| **8. 四平台上架節奏** | **Web + iOS + Android + macOS** 全平台同步推進工程就緒（帳號刪除、隱私條款、`PrivacyInfo.xcprivacy`、正式簽章配置、公證檢核），開發者憑證就位即送審；並結合 12+ 位真實學習者進行盲測兼 Google Play 14 天封閉測試。 |

```mermaid
flowchart LR
    A["外部流量 (Threads / LINE / Google SEO / 分享)"] --> B["免登入首屏: 原創 Podcast 即聽 + 30秒盲聽"]
    B --> C{"體驗完成或點擊收藏 / 新聞"}
    C --> D["一鍵 Google / Apple 登入 (直達今日, 無攔截牆)"]
    D --> E["15秒通勤引導: 節奏偏好 + 每日5分鐘目標"]
    E --> F["今日通勤閉環: 一鍵連播日報 + 到期FSRS + D+1情境Podcast"]
    F --> G["跨裝置 Sync V3 (Web <-> 手機)"]
    F --> H["完成今日任務 -> 分享30秒挑戰卡"]
    H --> A
```

---

## 二、階段進度矩陣

| Phase | 主題 | 狀態 | 分支 / 交付 |
| --- | --- | --- | --- |
| **Phase 1** | 零門檻免登入體驗 × 移除同步攔截牆 × 15 秒通勤引導 × 4 頁精簡導覽與統一複習中心 × 一鍵連播今日 5 分鐘日報 | **已完成 / 正式站已上線（2026-12-26）** | `main` `8062cd0` · `readPublicShowcase(us-central1)` · Live Hosting `e962b7f46b59d9fd` |
| **Phase 2** | 獨立 `lib/features/review/`（純 Dart FSRS-5）× Drift v35→v36 無損遷移舊收藏 × Sync V3 跨裝置複習同步 × 今日 5 分鐘習慣與連續天數（護盾） | **已完成 / 正式站已上線（2026-12-26）** | `feat/market-growth-phase-2` → `main` · `firestore.rules` · `projectReview*` Triggers · Live Hosting |
| **Phase 3** | `elp.kuroneki.uk` 成長引擎 × 原生 Deep Links × 分享挑戰連結與 PNG 成就圖卡 × 動態 OG 與原創 SEO 頁 × 每日 5 分鐘電子報 × Server-only `Entitlement`／漏斗埋點／App Check | **已完成 / 正式站已上線（2026-12-26）** | `feat/market-growth-phase-3` → `main` · `firestore.rules` · `publicOgProxy` · Live Hosting |
| **Phase 4** | 四平台上架工程（`deleteUserAccountData`、`/privacy` & `/terms`、iOS/macOS `PrivacyInfo.xcprivacy` & Associated Domains、Android Release Keystore & App Links、macOS 沙盒說明、5 天好評引導、本機通勤提醒偏好、PWA 安裝橫幅、`docs/store-release-runbook.md`） | **已完成 / 已併入 `main` 與正式站上線（2026-12-26）** | `feat/market-growth-phase-4` → `main` · `deleteUserAccountData` · `.well-known` · [store-release-runbook.md](store-release-runbook.md) |

---

## 三、各階段檔案與技術契約地圖

### Phase 1 — 零門檻體驗 × 通勤一鍵連播 × 4 頁極簡重塑
1. **後端公開原創體驗端點（未部署至正式環境，僅含程式與單元測試）**
   - `firebase-functions/shared-newsroom.cjs`：保留 `createSharedNewsroom` 需登入契約不變；新增並匯出 `createPublicShowcase({ db, bucket, clock })`，嚴格僅在 `isPublicOriginal(row)`（`row.kind === 'podcast' && row.analysis?.voice === 'synthetic'`）且通過 `platformCatalog/v1` 存活／雜湊驗證時才回傳完整集數與 5 分鐘短效 Signed URL（`action: 'index' | 'clip' | 'audio'`）。非原創新聞僅回傳 `teasers` 標題摘要（無 `srt`、無第三方封面／音訊 URL）。
   - `firebase-functions/index.cjs`：匯出 `exports.readPublicShowcase`。
   - `lib/core/firebase/firebase_endpoint.dart`：新增 `publicShowcaseFunction`。
   - `test/firebase/shared_newsroom.test.cjs`：涵蓋免登入、版權白名單隔離、非原創拒簽、刪除／雜湊不符阻擋與參數驗證測試。
2. **客戶端免登入體驗、無攔截登入與訪客資料一次性遷移**
   - `lib/features/listening_edition/news/shared_newsroom_client.dart`：新增 `NewsTeaser`、`PublicShowcaseClient` 與 `publicShowcaseClientProvider`。
   - `lib/features/listening_edition/news/news_view_model.dart`：未登入時嘗試載入公開原創 Podcast 與新聞預告，失敗時優雅降級不顯示錯誤警示（確保離線與 Debug 閘門相容）。
   - `lib/features/listening_edition/news/preview_recording_loader.dart` & `article_player_route.dart`：支援免登入播放公開原創 Podcast。
   - `lib/features/listening_edition/practice_view_model.dart`：未登入且存在公開原創客戶端時支援 `clip(...)` 試聽。
   - `lib/features/sync/widgets/sync_landing.dart`：移除 `SyncPreference.undecided` 強制停在帳號頁的攔截牆（登入直達 `今日`）；自動上傳私人本機檔案仍嚴格維持 opt-in。
   - `lib/features/sync/widgets/sync_consent_controls.dart` & `lib/features/auth/web/web_account_page.dart`：更新文案說明共享日報無須開啟本機檔案同步即可使用，並將「帳號密碼登入（唯讀）」收折至次要區塊。
   - `lib/features/listening_edition/news/guest_sign_in_sheet.dart`（新增）：輕量登入引導 Sheet。
   - `lib/features/listening_edition/edition_view_model.dart` & `edition_repository.dart`：新增 `onboardingDone`、`paceGoal`（`easy | balanced | challenge`）、`dailyMinutesGoal`（`5 | 10 | 15`），並提供 `local-default` → 首次登入帳號的一次性收藏合併與清理（確保第二個帳號不會繼承前一位訪客紀錄）。
3. **4 頁極簡導覽、統一複習中心與 15 秒通勤引導**
   - `lib/app/newsroom_header.dart` & `lib/app/adaptive_app_shell.dart`：精簡為 4 主分頁（`0=今日`、`1=複習`、`2=節目庫`、`3=我的`），次頁（`4=我的教材`、`5=共用雲端教材`、`6=帳號與設定`、`7=匯入雙語字幕`、`8=跨篇查句`）附返回列。
   - `lib/features/listening_edition/news/unified_review_view.dart`（新增）：整合「新聞與片語複習」與「單字庫」於單一分頁。
   - `lib/app/my_workspace.dart`：更新導覽常數並呈現目前通勤節奏／目標與偏好重設入口。
   - `lib/features/listening_edition/news/commuter_onboarding_card.dart`（新增）：登入後非阻斷 15 秒偏好卡片，可一鍵跳過。
4. **一鍵連播今日 5 分鐘通勤日報與首頁減法**
   - `lib/features/listening_edition/news/commuter_playlist.dart`（新增）：`buildDailyCommuterQueue`、`estimateQueueMinutes`、`commuterQueueProvider`（切換帳號自動重設）。
   - `lib/features/listening_edition/news/commuter_hero_card.dart`（新增）：訪客顯示立即試聽原創 Podcast；已登入顯示「▶ 播放今日通勤日報（N 篇 · 約 M 分鐘）」與「今日到期複習 K 詞」。
   - `lib/features/listening_edition/news/commuter_queue_bar.dart`（新增）& `reader_page.dart`：播畢自動切換下一篇（`Navigator.pushReplacement`），單句循環時不自動跳篇，支援結束連播。
   - `lib/features/listening_edition/news/front_view.dart` & `news_page.dart`：首頁移除重複 `StudyModeStrip`（已保留於閱讀器內），整理 `節目庫` 次層入口（含 `跨篇查句` 與 `共用雲端目錄`）並支援未登入新聞預告卡（點擊跳出登入 Sheet）。

### Phase 2 — 統一複習中心 × FSRS-5 × Sync V3 跨裝置同步 × 每日 5 分鐘習慣
- 新增 `lib/features/review/`（`domain/fsrs_scheduler.dart`、`domain/review_models.dart`、`data/review_repository.dart`、`services/daily_queue_builder.dart`、`widgets/daily_habit_card.dart`、`widgets/fsrs_review_page.dart`）。
- `lib/core/db/local_database.dart`：`schemaVersion` `35 → 36`，新增 `review_cards`、`review_logs`、`habit_daily_activity`、`review_sync_outbox`（全部嚴格帶 `owner_id` 隔離），無損遷移 `EditionRepository` 舊收藏。
- `firestore.rules` + `firebase-functions/sync-v3-review.cjs`：新增 `users/{uid}/reviewCards`、`reviewLogs`（append-only）、`habitDays` 與 server-only `syncV3/reviewState` 投影（唯讀帳號禁寫）。

### Phase 3 — `elp.kuroneki.uk` 成長引擎 × 分享裂變 × SEO × 電子報 × Pro 預留
- 採零新增相依方案：純 Dart `lib/core/routing/app_deep_link.dart`＋原生 `MaterialApp(onGenerateRoute: ...)`（保留 `--no-pub` 與四平台穩定建置），支援 `/today`、`/podcast/:id`、`/challenge/:id`、`/news/:id`、`/review`、`/privacy`、`/terms`。
- 新增 `share_card_sheet.dart`（短連結＋Editorial PNG 學習成就圖卡）、`firebase-functions/public-og-proxy.cjs`（LINE/Threads/FB 爬蟲動態 OG 預覽與原創 Podcast 雙語 SEO 頁／`sitemap-originals.xml`）與 `firebase-functions/daily-digest-preview.cjs`。
- 公開靜態 `web/welcome.html`、`web/privacy.html`、`web/terms.html`；`web/index.html` 補齊繁中 Meta/OG 與零 JS 啟動骨架畫面。
- 可選每日 5 分鐘電子報偏好（`users/{uid}/preferences/digest`，預設關閉）與 `lib/features/digest/digest_preference_provider.dart`。
- 新增 `lib/core/entitlements/entitlement.dart`、`lib/features/entitlements/entitlement_provider.dart` 與 server-only `users/{uid}/entitlements/current`（預設 `early_access_free`，預留 `free`/`pro`）。
- 擴充 `lib/core/analytics/analytics_service.dart` 為 18 個零參數漏斗事件（絕不傳送音訊／字幕／私人檔名），並於 `readPublicShowcase` 預留 `ELP_PUBLIC_APP_CHECK_ENFORCED`（預設 `false` 監控模式）。

### Phase 4 — 四平台上架合規與營運就緒
- 已新增 `firebase-functions/delete-user-account.cjs`、`lib/features/auth/delete_account_dialog.dart`（要求輸入 `DELETE` 確認，刪除 `users/{uid}` Firestore/Storage/Auth 且絕不影響平台共用教材）。
- 已更新 `android/app/build.gradle.kts`（讀取 `android/key.properties` 正式簽章並保留 `key.properties.example`）、`AndroidManifest.xml`（`POST_NOTIFICATIONS` 與 `elp.kuroneki.uk` App Links）。
- 已新增 `ios/Runner/PrivacyInfo.xcprivacy`、`macos/Runner/PrivacyInfo.xcprivacy`、`ios/Runner/Runner.entitlements`（Associated Domains）、`web/.well-known/apple-app-site-association`、`web/.well-known/assetlinks.json`、`config/storage-cors.json`。
- 已新增 5 天連續通勤溫和好評引導（`rating_prompt_policy.dart` / `rating_prompt_banner.dart`）、本機通勤提醒偏好（`commuter_reminder_provider.dart`）與 Web PWA 安裝橫幅（`pwa_install_banner.dart`）。
- 外部主控台 DNS／Keystore／Team ID／Play 14 天封閉測試檢核清單見 [store-release-runbook.md](store-release-runbook.md)。

---

## 四、標準驗證命令（Windows PowerShell 5.1）

```powershell
# 1. Flutter 靜態分析（必須 0 issues）
C:\Users\user05\develop\flutter-3.50.1-elp\bin\flutter.bat analyze --no-pub lib test

# 2. Flutter 核心與 Phase 1 測試
C:\Users\user05\develop\flutter-3.50.1-elp\bin\flutter.bat test --no-pub test/news test/listening_edition test/features/sync/sync_landing_test.dart

# 3. Firebase Functions 單元測試
node --test test/firebase/shared_newsroom.test.cjs

# 4. Python Newsroom 工具測試
python -m unittest discover -s tool/newsroom -p "test_*.py"

# 5. 架構閘門（必須 blockers = 0）
python tool/architecture_gate.py

# 6. 格式檢查
git diff --check

# 7. 部署至受保護 Debug 頻道（不動正式站）
python tool/deploy_debug_web.py
```

---

## 五、北極星產品指標（真人封閉測試追蹤）

1. **訪客首次播放率**（目標 ≥ 60%，開聲時間 < 10 秒）
2. **訪客轉登入率**（目標 ≥ 25%）
3. **次日留存 D1 / 七日留存 D7**（先建立基線，目標 D1 ≥ 35%、D7 ≥ 15%）
4. **隔日新語境無提示聽辨率**（對照原句重聽數據）

---

## 六、給下一個接手 Agent 的指示

1. 先執行 `git status -sb` 與 `git log -n 5 --oneline` 確認當前分支與已完成 Phase。
2. 遵循「開發分支 → Debug 頻道體驗 → Owner 確認後正式發布」，**嚴禁**在未獲授權下直接發布 `live` Hosting 或正式 Cloud Functions／Rules。
3. 本機 Dart SDK 必須使用 `C:\Users\user05\develop\flutter-3.50.1-elp\bin\cache\dart-sdk\bin\dart.exe`（3.14.0）；Shell 為 Windows PowerShell 5.1（用 `;` 與 `npm.cmd`，不可用 `&&`／`||`）。
4. 若修改 UI 或新增 Dart 模組，務必確認 `python tool/architecture_gate.py` 為 **0 blockers**（新類別 ≤ 280 行、函式 ≤ 70 行、避免跨層直接 import 基礎設施）。
5. 開始新 Phase 前，先更新本文件「二、階段進度矩陣」的狀態欄。
