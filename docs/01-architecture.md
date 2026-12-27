# 系統架構與資料流

## 1. 一眼看懂全貌

```mermaid
flowchart TD
  F[iCloud Drive / 本機檔案] --> A[macOS FolderAccess + Scan]
  M[手機/桌面手動匯入] --> I[ImportCoordinator]
  A --> I
  I --> P[SRT Parser + Filename Matcher + Aligner]
  I --> L[Local SQLite v36 / App-managed media]
  P --> L
  L --> O[SQLite Outbox：音訊、字幕、進度、學習內容]
  O --> U[Firebase Storage: binaries]
  O --> D[Firestore: Sync V3 單軌事件與進度]
  D --> S[其他裝置前景同步與按需下載]
  U --> S
  S --> R[Local SQLite + media cache]
  R --> E[AudioEngine + SubtitleSynchronizer]
  E --> V[PlayerViewModel / Flutter UI]
  V --> X[PlaybackProgress / Bookmark]
  X --> O
```

**資料方向**：使用者檔案 → 授權來源 → 匯入與識別 → 本機可靠保存 → 冪等雲端發佈（Sync V3） → 異機取用 → 播放與學習 → 進度回寫。不可用「一個 Repository 做全部」代替因果鏈。

## 2. 程式模組和依賴方向（Clean Architecture V2）

```text
lib/
  main.dart                # 平台分派入口
  main_native.dart         # 原生組合根（AudioService、iCloud、OAuth）
  main_web.dart            # Web 組合根（Web Auth、Wasm DB）
  app/                     # Bootstrap、殼層導覽與共用路由（不含業務持久化）
    english_learning_app.dart
    adaptive_app_shell.dart
    newsroom_header.dart
    my_workspace.dart
    workspace_summary_provider.dart
    shell_routes.dart
    legal_pages.dart
  core/                    # 零 feature 依賴之純核心與契約
    account/               # AccountScope 與 provider（不含 DB）
    analytics/             # 匿名事件記錄契約
    audio/                 # AudioEngine 單一入口、平台 Adapter、clip port、格式化工具
    db/                    # AccountDatabaseService、LocalDatabase facade
      schemas/             # 依領域拆分之 DDL 定義（維持 schema v36）
      migrations/          # schema v2→v36 遷移腳本
    design_system/         # Editorial Reader tokens 與共用元件
    diagnostics/           # 播放診斷 store 契約與平台 Adapter
    files/                 # App 私有檔案、雜湊、AudioImportSource、FolderGrant 值型別
    firebase/              # Firebase 端點、HTTP 契約、VerifiedStreamReader
    media_cache/           # 原生/Web 媒體快取 gateway
    platform/              # macOS 授權資料夾 MethodChannel gateway
    routing/               # Deep link 解析
    sync/                  # 同步契約、Outbox、進度合併規則
  features/                # Feature-First Clean MVVM（零 codegen）
    auth/                  # {data, services, providers, presentation} 登入、帳號刪除
    bookmarks/             # {domain, data, providers} 收藏錨點與重定位
    dictionary/            # {domain, data, providers, services, widgets} 查字與單字庫
    digest/                # 通勤電子報與提醒偏好
    entitlements/          # 方案權限層
    learning/              # 精聽揭露、逐句操作、循環狀態機
    learning_content/      # {domain, data, services, widgets} 教材版本、個人學習與筆記 UI
    library/               # {domain, data, services, presentation/pages, widgets} 教材庫與資料夾
    listening_edition/     # {domain, data, providers, presentation/{today,reader,practice,catalog,widgets}}
    player/                # {services, widgets} PlayerViewModel 協調器與播放工作區
    progress/              # {domain, data, services} checkpoint、確認位置與衝突佇列
    pwa/                   # Web PWA 安裝橫幅
    review/                # {domain, data, services, widgets} FSRS-5 複習排程與習慣
    subtitles/             # {domain, data, services} SRT、雙語拆軌、對齊與獨立字幕檔
    sync/                  # {domain, data, services} Sync V3 單軌同步協調、下載與狀態格式
firebase-functions/
  index.cjs                # 精簡宣告式註冊表（<= 150 行）
  src/                     # Node 22 CommonJS 領域模組（零跨根路徑 require）
    auth/                  # 帳號刪除與唯讀帳號配發
    content/               # 私人教材遷移
    explorer/              # 檔案管理介面
    growth/                # 成長與電子報偏好
    media/                 # 媒體播放授權
    newsroom/              # 通勤日報發佈與 OG/SEO 代理
    progress/              # syncProgress Callable 與交易
    shared/                # 共用驗證器與 canonical hash
    sync_v3/               # Sync V3 事件、觸發器與 schema
test/firebase/             # Cloud Functions 單元與 emulator 測試
tool/
  architecture_health.py          # Phase 7 鎖定 AST 掃描器（勿修改）
  architecture_gate.py            # Phase 7 鎖定棘輪比對器（勿修改）
  architecture_strict_audit.py    # Clean Architecture V2 嚴格稽核（client + functions）
  migrations/sync_v3/             # 歷史一次性切換腳本（非 runtime）
```

依賴方向：`View → ViewModel / Provider → Repository 介面（domain/）→ Repository 實作（data/）→ Service`。
- `core/` 禁止匯入 `features/`；`domain/` 禁止匯入 UI/Firebase/DB SDK 或外層實作。
- `Repository` 禁止直接依賴其他 `Repository` 實作（`repository_dependency_same_feature == 0`、`repository_dependency_cross_feature == 0`）；跨源協調交由 Coordinator / Service。
- `View` 禁止直接匯入 `lib/core/db/`、`lib/core/firebase/`、`lib/core/platform/` 或 concrete `data/`。
- 全專案循環依賴 `SCC = 0`。

### 主要資料流與資源持有者

| 流程 | 主要入口 | 狀態與資源邊界 |
|---|---|---|
| 啟動、離線庫與切帳號 | `main_native.dart` / `main_web.dart`、`english_learning_app.dart`、`account_scope_providers.dart` | 帳號變更前等待原播放工作階段釋放。`account_database_providers.dart` 僅管理 DB 生命週期。 |
| 手動匯入與 Mac 掃描 | `libraryImportProvider`、`FolderSourceViewModel`、`FolderImportReconciler` | 檔案選擇器或 Folder Gateway 交由分階段 Reconciler 處理；來源失效不刪除收藏與學習紀錄。 |
| 播放、字幕與精聽 | `PlayerViewModel`、`PlayerOpenCoordinator`、`PlayerInterruptionCoordinator`、`PlayerTrackBookmarkCoordinator` | ViewModel 為薄狀態持有者，協調開檔、暫時中斷與字幕/收藏；`AudioEngine` 為唯一 `AudioPlayer` 入口。 |
| 學習筆記與原音預覽 | `LearningNotesPage`、`LearningNoteTile`、`LearningNotesContextualList` | 拆分為獨立 Editorial 元件，保留原句與 AI 例句邊界、帳號與字幕版本防呆。 |
| 收藏、續播與衝突 | `BookmarkListViewModel`、`PlaybackProgressRecorder`、`SqliteProgressRepository` | 收藏保存原文與時間錨點；進度交易寫入 SQLite，遠端位置僅於開啟教材時續播。 |
| Sync V3 單軌同步與下載 | `FirebaseSyncViewModel`、`SyncDownloadCoordinator`、`SyncPassOrchestrator`、`RemotePlaybackResourceHydrator` | V1/V2 分支已淘汰，統一使用 Sync V3 事件、觸發器與 `SyncDownloadCoordinator`。 |
| 通勤日報與獨立閱讀器 | `listening_edition/{domain,data,providers,presentation}` | 維持 `ReaderPage` 與 `PlayerPage` 雙 UX 流程及既有 `SharedPreferences` keys 相容。 |
| 憑據、帳號刪除與雲端 | `FirebaseAccountSession`、`account_deletion_providers.dart`、`firebase-functions/index.cjs` | 帳號刪除指令經 provider/service 呼叫後端；Functions 採 `src/` 領域分層與 `<= 150` 行入口。 |

## 3. 技術決策與邊界
| 範圍 | 選定 | 說明 |
|---|---|---|
| Flutter UI | Flutter Material 3 + Editorial Reader v1.0 | 原生與 Web 共用 `lib/core/design_system/`，統一 `LibraryPage` 與 `WebLibraryPage` wrapper。 |
| 狀態管理 | Riverpod（零 codegen） | 不混用 `ChangeNotifier` / `provider`，維持 `--no-pub` 建置。 |
| 音訊 | `just_audio` + `audio_session` | `AudioPlayer` 與 `just_audio` 僅限 `lib/core/audio/just_audio_player_port.dart`。 |
| 本機資料庫 | Drift + SQLite (schema v36) | 拆分 `core/db/schemas/` 與 `core/db/migrations/`，保留既有使用者資料。 |
| 雲端後端 | Firebase Auth / Firestore / Storage / Node 22 Functions | Sync V3 單軌架構；`firebase-functions/` 零測試檔與零跨根路徑 require。 |
| iCloud folder | macOS Swift + Security-Scoped Bookmark | local-only 授權；純值型別 `FolderGrant` 歸於 `core/files/`。 |

## 4. 不可跨越的契約
- `AudioEngine` 是唯一調用播放器 instance 的入口；消費者不取得 `AudioPlayer`。
- `SubtitleTrack` 的時間資料以整數毫秒（非 float 秒），對齊結果不可破壞原始字幕。
- 教材、字幕與進度的雲端寫入經 SQLite Outbox 與 Sync V3 協定。
- Security-Scoped Bookmark 只能在裝置本地安全保存，不同步到 Firebase。
- 同一教材內容雜湊與教材 UUID 是兩種身分：不同來源、同檔案可共享 binary，不能無條件合併播放紀錄。
- 雲端 Firestore snapshot 不應直接觸發正在播放的遠端 seek。
- Phase 7 SHA-256 鎖定的 `tool/architecture_health.py`、`tool/architecture_health_ast.dart`、`tool/architecture_gate.py`、`tool/architecture_commit_gate.py` 與歷史 `docs/agent/architecture-health/baseline.json` 維持不可變更；V2 新增稽核置於 `tool/architecture_strict_audit.py` 與 `baseline-v2.json`。

## 5. 初始化、生命週期與隔離
Flutter App 啟動先提供本機教材庫，可在 Firebase 不可用時離線使用。Firebase 同步由帳號、同意與前景操作觸發。使用者切換帳號時依 UID 選擇 DB 和佇列，原帳號的離線資料與待送工作仍存於該帳號空間。播放訂閱、檔案監看與播放器由各自的資源持有者負責回收。

## 6. 驗收
架構稽核：`python -B tool/architecture_gate.py`（相對任務前快照 0 blockers）與 `python -B tool/architecture_strict_audit.py`（全客戶端＋Cloud Functions 嚴格不變量 PASS）。最新比較與基線見 [Architecture Health README](agent/architecture-health/README.md)。
