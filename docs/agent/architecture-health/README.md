# ELP Architecture Health Baseline v1.0

日期：2026-12-05（台灣）。階段：Phase 3，僅建立觀測基準，尚未導入阻擋式 Quality Gate。

## 1. 範圍、證據與重現

- 分支 main，HEAD 62b0248d8520df3a41b080ec43290cc6711e7764；原有 20 個未提交檔案，其中 10 個為 lib Dart。基準是實際工作目錄，不等於已提交 HEAD。
- Dart 3.14.0；既有 lockfile analyzer 14.7.0；GitNexus 1.6.12。未新增套件、未存取 Firebase、未執行部署。
- 完整掃描 lib/**/*.dart（排除 *.g.dart、*.freezed.dart），共 275 檔案。AST 解析 Import/Export、條件式替代路徑、類別及具實作的具名方法／函式／建構子。未做型別解析或 Runtime Trace。
- 不含測試、教材生成工具、8 個 Firebase Functions CJS、原生 Kotlin/Swift 和 Web JS 橋接的完整複雜度／重複度分析；本基準適用 Flutter 客戶端，非全堆疊品質認證。
- 規則依 AGENTS.md、docs/01-architecture.md（分層、Repository 邊界、AudioEngine）及既有 engineering Skill；候選仍需人工判斷。
- baseline.json 保存全部內部依賴邊、模組 Fan-in/out、強連通群組、類別／方法度量、重複候選、分層候選及原始碼 SHA-256。原始碼不會複製到 JSON。工具會比對掃描前後的來源雜湊及 HEAD，避免混入掃描期間的改動。
- 可重現（在 repo root、已有 .dart_tool/package_config.json 下）：

```sh
python3 tool/architecture_health.py --output /tmp/elp-architecture-current.json
gitnexus check --cycles --json -r english_learning_player
PYTHONDONTWRITEBYTECODE=1 python3 -m unittest discover -s tool -p test_architecture_health.py
dart analyze tool/architecture_health_ast.dart
```

首次基準 baseline.json 不應被例行掃描覆寫；後續以新快照比較。未要求在每次 commit 執行此工具。

## 2. 量測摘要

| 指標 | v1.0 |
|---|---:|
| Dart 檔案／實體行數 | 275 / 47,323 |
| 類別／具實作的具名可執行宣告 | 422 / 1,809 |
| AST 解析診斷／未解析內部匯入路徑 | 0 / 0 |
| Import/Export 內部指令／去重邊 | 1,065 / 1,060 |
| 跨模組指令／方向 | 567 / 116 |
| 模組（core、features 子模組及 app/入口） | 23 |
| SCC（含所有條件式替代路徑） | 4 |
| 類別 span >= 300 / >= 1000 | 33 / 6 |
| 類別具實作宣告 >= 25 | 13 |
| 方法 span >= 80 / 決策分數 >= 15 | 91 / 108 |
| 決策分數 >= 40 | 14 |
| 精確重複片段配對 >= 60 tokens | 19（跨檔 6，同檔非重疊 13） |
| 正規化整體函式群組 >= 80 tokens | 1 |
| 正規化局部片段配對 >= 100 tokens、覆蓋較短方法 >= 50% | 3 |
| 分層／依賴候選指令 | 46 |

類別及方法 span 含空白、註解；決策分數為 1 + if/collection-if/loop/collection-for/ternary/catch/switch-case/&&/||/?? 等 AST 節點數，含巢狀閉包，不等同標準 McCabe 或 Cognitive Complexity；不是硬性違規。重複偵測用方法 token 串，不涵蓋任意資料宣告或跨方法流程；正規化泛化識別字及部分字面值，局部窗每 4 tokens 取樣，可能漏報／誤報。所有候選需看語意，不能把配對數當真實重複功能數。

## 3. 循環依賴

GitNexus 原生檢查 exit 1、8 條循環、2 個強連通群組（保留 gitnexus-cycles.json）。AST 得 4 個 SCC，因條件式替代路徑也納入，兩者分母不同。

| ID | 群組 | 判斷／建議 |
|---|---|---|
| C01 | core/db/local_database.dart:8 ↔ core/sync/learning_outbox_entry.dart:6 | P1，直接雙向依賴；先確認 schema/交易契約，必要時抽純資料契約。 |
| C02 | dictionary_dependencies、original_context_playback、player_view_model、player_dependencies、playback_prewarm_provider、firebase_sync_dependencies | P1，跨 feature 的 6 檔強連通群組；優先研究播放命令介面、DI 組合與同步協調邊界，避免一律抽更多 service。 |
| C03 | playback_log_store.dart + native/web | P3，條件式 Factory/Adapter 互引；建議列為待核准例外，並非所有平台實作同時載入。 |
| C04 | firebase_http.dart + native/web | P3，同上。 |

C02 已驗證直接 Import：original_context_playback:7 → player_view_model；dictionary_dependencies:10/11/14 → player_dependencies/player_view_model/original_context_playback；player_view_model:27/32/33 → firebase_sync_dependencies/player_dependencies/playback_prewarm_provider；player_dependencies:8、playback_prewarm_provider:10 → firebase_sync_dependencies；firebase_sync_dependencies:8 → dictionary_dependencies。未證明 Runtime 循環、Bug 或記憶體洩漏。

## 4. 耦合熱點

| Module | Fan-in | Fan-out | 跨模組指令 |
|---|---:|---:|---:|
| features/player | 8 | 15 | 123 |
| features/sync | 8 | 13 | 114 |
| features/library | 8 | 10 | 69 |
| app | 2 | 9 | 53 |
| features/learning_content | 4 | 10 | 36 |
| features/dictionary | 4 | 10 | 32 |
| features/progress | 3 | 4 | 25 |
| features/auth | 4 | 6 | 18 |

Fan-in/out 為不同模組數，非呼叫次數。高 Fan-out 的協調器可能合理；C02 與巨型協調類別共同構成治理重點。禁止新增依賴前，需確認現行組合根及允許的契約。

## 5. 大型類別及決策熱點

| Class | Span | 宣告數 | 最大決策分數 |
|---|---:|---:|---:|
| _LearningNotesPageState | 1421 | 27 | 95 |
| PlayerViewModel | 1417 | 60 | 64 |
| SqliteMaterialRepository | 1312 | 38 | 30 |
| FirebaseSyncRuntime | 1255 | 48 | 28 |
| LocalDatabase | 1115 | 37 | 28 |
| _PlayerPageState | 1011 | 14 | 58 |
| _LearningNoteTileState | 981 | 18 | 84 |
| SqliteProgressRepository | 767 | 25 | 21 |
| SqliteLearningContentRepository | 682 | 33 | 18 |
| FirebaseSyncViewModel | 660 | 30 | 58 |

代表方法：learning_notes_page.dart:427 _content（405 行，95）、folder_import_reconciler.dart:60 reconcileInventory（495 行，91）、account_snapshot.dart:89 _validateRecords（190 行，85）、learning_notes_page.dart:1583 build（390 行，84）、learning_clip_playback.dart:17 play（183 行，71）、player_view_model.dart:95 open（325 行，64）。不把 UI build 的 declarative branch 等同業務複雜度；LocalDatabase schema 也不同於 ViewModel。

歷史 WP-16 文件基準 bf17892 記載 PlayerViewModel 465 行、SqliteProgressRepository 409 行；現行 AST class span 分別 1417、767。口徑未必相同，不視為精確增幅，但確實顯示值得重訪責任拆分。優先 PlayerViewModel、FirebaseSyncRuntime（同步一致性／成本）、SqliteMaterialRepository（資料安全）、FolderImportReconciler（狀態與流程）；UI 大型 build 列 P2，不拆 Widget 只為行數。

## 6. 重複實作

已閱讀原始碼確認：
- D01 P2：subtitle_aligner.dart:12 / subtitle_synchronizer.dart:55，排序比較器完全一致（startMs→endMs→id）；考慮共用純 Dart comparator。
- D02 P2：library_material_list.dart:584 / playback_history_page.dart:225，時間格式化規則一致；可重用 formatting helper。
- D03 P1：firebase_learning_sync.dart:297、firebase_standalone_subtitle_sync.dart:140、firebase_subtitle_sync.dart:318 的 _verifiedRead，結構相同（流式讀取、上限、長度及 SHA-256 驗證），錯誤語意 _conflict/_invalid 不同；安全重用需保留各 caller 的錯誤類型、UID、大小檢查。
- D04 P2：sqlite_playback_resume_state.dart applyRemoteCanonical/applyResolution、sqlite_material_repository.dart replaceCloudCatalog/applyAccountSnapshot；重複候選涉及交易／同步語意，須先比較資料契約，禁止直接合併。
- 其餘精確配對與正規化片段全部列在 JSON；Auth、Firestore read/write/delete、Web/native widget 等共有流程可能是必要的對稱或平台差異，未逐一判定應重構。候選之間可能重疊，不加總。

## 7. 分層與規則

46 條 Import 候選：View→infrastructure 32、View SDK 1、Core→Feature 3、Domain→outward 2、同 feature repository 7、跨 feature repository 1。這是分類啟發式，非 46 條已證實違規。

| ID | 原始碼證據 | 判斷 |
|---|---|---|
| L01 | core/files/app_media_store:8、media_store:4、web_media_store:10 → library/domain/audio_import_source | 反向依賴已確認；共用 AudioImportSource 型別可歸入 core/files，先評估影響。P2。 |
| L02 | learning_notes:3、learning_playback_index:4 → learning_content_repository.dart | Domain 使用同檔 LearningRevision、LearningContentSnapshot、LearningItemKind 等型別，未證明呼叫 Repository；型別位置耦合，建議分離純資料契約。P2。 |
| L03 | sqlite_personal_learning_repository.dart:116 | 直接建構 SqliteLearningContentRepository 並呼叫 current(materialId)，明確跨 Repository 實作，與 docs/01-architecture.md 規則不符；先保留現有 SQLite 交易原子性及帳號驗證，再評估 query/service。P1。 |
| L04 | library_item_actions.dart:82-83 | View 直接透過 materialRepositoryProvider.future 呼叫 listSubtitleTracks；確認繞過 ViewModel 的資料讀取。P2；不是直接 SQL 寫入，先考慮 view model/command adapter。 |
| L05 | sqlite_material_repository.dart:19,27,43-44 | 引入並 implements StandaloneSubtitleFileRepository；委派 SqliteStandaloneSubtitleFileStore，不能因 interface import 認定違規。 |
| L06 | player_page.dart:966 | flutter/services.dart 為 Clipboard 功能，非直接 Audio/Firebase/DB SDK，列誤報候選。 |
| L07 | main_native.dart/main_web.dart | 組合根需接線，非一般 View layer；候選由同檔 Widget 觸發，不列為已證實違規。 |

一般 Repository 實作 import 自己的 interface 是合理依賴（不可用同檔名後綴直接判定違規）。View import 帳號 scope、資料型別或 provider 也不等同直接操作 DB。尚未將其餘每條候選人工分類，不設全數阻擋。

正向檢查：全 lib 的文字掃描只在 core/audio/just_audio_player_port.dart:15 找到 AudioPlayer(...) 建構，just_audio import 亦只有該檔；未發現 View 的 Drift/Firebase Firestore/Storage SDK 直接 import。Domain 不當 UI/SDK import 候選 0。這只是靜態範圍的正向證據，不等同保證任何間接呼叫或遠端行為均合規。

## 8. Phase 4/5 建議（尚未實施）

- Ratchet：先禁止新增未核准循環、明確的 UI 直接資料持久化或播放器 instance、實作直接耦合及跨層反向依賴。既有候選採 identity/edge diff，不使用單一總數掩蓋新舊問題。
- 高複雜度與重複候選先 Warning；更新同一類別時以職責與測試為基礎，不為數字硬拆。
- GitNexus 提供查詢、Impact/Diff；AST 提供穩定 import 與語法基線；原始碼/測試證據仍是必要條件。介面 DI、動態 dispatch、跨語言漏邊與平台條件皆需人工補查。
- 不同功能修改按風險選擇性執行，保持 MVP 快速迭代。WP-33.17 未提交變更完成後再保存新快照、重新驗收 CodePilot 自動圖譜路由。
- 不引入新的 Skill、CI 強制 Gate 或重構，等後續授權。

## 9. 驗收

PASS：AST 掃描 275 檔、0 parse diagnostics；GitNexus 循環檢查正常回報 cycles_found（exit 1 是有循環，不是工具故障）；Dart audit script 靜態分析無問題；Python 4 個 smoke tests 全通過；兩次獨立掃描 JSON byte-identical；git diff --check PASS。未執行產品完整 flutter analyze、flutter test、Firebase Emulator、實機或平台 build（非功能修改）。沒有改動原有 20 個開發中的檔案、沒有 commit/push/部署。工具與報告為新增檔案。

from pathlib import Path
import sys
readme=Path('docs/agent/architecture-health/README.md')
s=readme.read_text()
assert '## 10. Phase 5' not in s
readme.write_text(s.rstrip()+'\n\n'+''.join(sys.argv[1:])+'\n')
p=Path('.agents/skills/english-learning-player-engineering/SKILL.md')
s=p.read_text()
old='# After implementation, in the same shell or using the recorded absolute audit_dir:\npython3 tool/architecture_health.py --output "$audit_dir/after.json"'
new='# After implementation, in the same shell or using the recorded absolute audit_dir:\npython3 -B tool/architecture_gate.py --before "$audit_dir/before.json" \\\n  --json-output "$audit_dir/gate.json"'
assert s.count(old)==1
s=s.replace(old,new).replace('python3 tool/architecture_health.py --output "$audit_dir/before.json"','python3 -B tool/architecture_health.py --output "$audit_dir/before.json"')
anchor='- Compare both the task-local before/after and the historical baseline for trend.'
assert s.count(anchor)==1
s=s.replace(anchor,'- Run the executable Architecture Gate for architecture-sensitive implementation tasks; exit 0 PASS/PASS_WITH_WARNINGS (review warnings), exit 1 FAIL (fix blockers), exit 2 BLOCKED (resolve missing/stale/incompatible evidence). The default after scan validates current working-tree source and compares against both task before and history. Do not substitute history for before, overwrite existing reports, or claim a live pass from offline comparison. Reuse the recorded absolute audit_dir and a new report filename after fixes.\n'+anchor,1)
old='- This V2 workflow is Agent guidance, not an installed CI/pre-commit enforcement mechanism. Do not claim a machine-enforced Quality Gate until Phase 5 is implemented and tested.'
new='- Phase 5 provides an executable static Quality Gate with nonzero exit codes; invoke it for architecture-sensitive changes before completion and any authorized commit. It is not a Git hook or CI enforcement mechanism. Review source/runtime contracts beyond its import and metric coverage; do not equate PASS with runtime correctness. Explicitly approved exceptions require recorded review; there is no automatic bypass.'
assert s.count(old)==1
p.write_text(s.replace(old,new))
p=Path('AGENTS.md');s=p.read_text()
old='簡單修改不強制全量掃描。'
assert s.count(old)==1
p.write_text(s.replace(old,old+' 架構敏感修改完成前必須執行 Skill 指定的 `tool/architecture_gate.py`，處理 FAIL／BLOCKED 並審查 Warning；不得以歷史基線冒充本次修改前快照。'))
p=Path('docs/agent/PROMPT_GUIDELINES.md');s=p.read_text()
old='不將候選數視為已確認違規。'
assert s.count(old)==1
p.write_text(s.replace(old,old+' 架構敏感實作 Prompt 要求執行 `tool/architecture_gate.py`（本次 before、當前 after）、處理 exit 1/2 及審查 Warning，不以 Gate PASS 取代針對性測試。'))
## 10. Phase 5 — Architecture Diff Comparator / Quality Gate

`tool/architecture_gate.py` is the local executable ratchet. It reuses the existing
schema-1 AST inventory without extra dependencies or changes to the historical
`baseline.json`. Run from the ELP repo root, with Dart and the existing package
configuration available.

### Normal architecture-sensitive task

```sh
audit_dir=$(mktemp -d "${TMPDIR:-/tmp}/elp-health.XXXXXX")
python3 -B tool/architecture_health.py --output "$audit_dir/before.json"
# Implement the authorized task, keeping unrelated changes intact.
python3 -B tool/architecture_gate.py --before "$audit_dir/before.json" \
  --json-output "$audit_dir/gate.json"
```

The gate scans current source by default, validates the snapshot, compares it
with the task-local before snapshot, and independently reports historical trend.
Do not use the historical baseline as a substitute for an actual pre-edit
snapshot. Keep the temporary directory path for a task across turns; if a
report already exists choose a new report filename. JSON output is create-only.

Saved comparisons: use `--after PATH` to verify an existing snapshot still
matches the current source hash, HEAD and branch. Use `--after PATH --offline`
only to review saved snapshots (no current-worktree claim). `--json` returns
the full structured report; `--history PATH` selects a comparison history,
not a way to change task-local pass/fail. Review any concurrently modified
files and before provenance; the tool cannot independently prove when an
agent captured before. It analyzes working-tree Dart sources, not a staged-only
commit or runtime behavior.

| Exit | Status | Required response |
|---|---|---|
| 0 | PASS | No new task-local machine-detected blocker or warning. Run other applicable tests. |
| 0 | PASS_WITH_WARNINGS | Review warnings, justify legitimate growth or fix avoidable debt. Not a blanket clean bill of health. |
| 1 | FAIL | Resolve every new blocking edge/boundary and rerun. |
| 2 | BLOCKED | Snapshot/schema/scope/threshold mismatch, invalid or inconsistent data, parse errors, unresolved imports, stale after, scanner failure or output error; do not claim pass. |

### Blocking policy v1

- NEW_CYCLIC_EDGE: recalculate SCC from all internal Import/Export edges.
  Compare source, target, kind and conditional identity, not cycle count.
  Blocks newly cyclic old edges, new edges within an existing SCC, new SCCs,
  and self-loops. Existing conditional Native/Web SCCs are unchanged debt;
  a new conditional edge is not automatically exempt. Conservative union
  of platform variants may require source review.
- NEW_LAYER_BOUNDARY: new Core→Feature and Domain→UI/platform SDK candidates;
  Domain→View/ViewModel/composition imports; View→selected direct
  Firestore/Storage/Drift/SQLite/just_audio SDK imports, known database/HTTP
  implementation entry points, or concrete SQLite Repository implementation;
  Domain/Repository→concrete SQLite Repository implementation imports.
  Exact main.dart/main_native.dart/main_web.dart composition roots are not
  treated as ordinary Views. These are import-policy checks, not proof that
  a concrete instance was constructed or data was written.
- Other Import candidates (e.g. Repository interface/DTO, Clipboard,
  account-scope providers) are LAYER_REVIEW warnings. Do not assume all
  heuristic candidates are violations. No generic ignore/force-pass switch
  or automatic baseline replacement. An approved exceptional design must
  be reviewed explicitly and recorded in the existing WP/decision record;
  the gate does not attest approvals or silently suppress blockers.

### Review warnings

- COUPLING_GROWTH: new module direction or increased cross-module directives.
- CLASS_GROWTH / METHOD_GROWTH: existing decision score or maximum score
  increases (even below threshold); new/expanded large classes/methods
  at the historical span/declaration/decision thresholds.
- AMBIGUOUS_SYMBOL_REVIEW: repeated same-name declarations are not collapsed;
  compare metric multisets and inspect source/signatures if they changed.
  Line shifts alone do not introduce a finding. Renames/moves are not
  automatically mapped; inspect task diff.
- CLONE_REVIEW: new/increased exact/normalized clone pairs or shape groups.
  Candidate pairing is conservative, not evidence that consolidation is safe.
- Report removed cyclic edges, layer candidates, reduced coupling and removed
  clone pairs separately. Historical delta is trend only: task-local before/after
  determines exit status so unrelated existing debt does not block work.

### Limits and integration

This is a local executable gate wired into Engineering Skill V2 for
architecture-sensitive changes; it does not install Git hooks or CI, rewrite
product code, or require a full scan for copy-only/UI spacing/documentation.
It covers existing Phase 3 syntax-level Dart inventory, not semantic type
resolution, direct calls through existing imports, all dynamic dispatch,
native/JS backend, actual Firebase read costs, or runtime ownership.
Continue reviewing concrete Repository construction, AudioEngine usage,
account isolation, transaction atomicity, outbox semantics, offline behavior
and remote polling through source, GitNexus and targeted tests. The gate's
exit status must not be treated as proof of these runtime contracts.
If an approved rule or scanner schema changes, validate comparability and
explicitly version a new reference; retain the original Phase 3 baseline.

Validation command:
```sh
PYTHONDONTWRITEBYTECODE=1 python3 -m unittest discover -s tool -p 'test_architecture*.py' -v
```

The suite includes synthetic identity/cycle/rule/complexity/clone/CLI tests
and an isolated real Dart AST fixture: unchanged legacy debt passes, a method
decision increase warns, a same-count cycle replacement plus new hard import
boundaries fails, and a missing local import blocks. It never modifies ELP
product sources. The temporary fixture Git history is separate from ELP.

## 11. Phase 6 — Real-source agent iteration acceptance (2026-12-05)

Scope: current conversation agent executed three representative development tasks on a detached local clone of HEAD c2792b6fe95292b6b7654358bf95282d86d0f82a, including Phase 3–5 uncommitted governance files. Original ELP lib source hash matched historical baseline. Flutter 3.50.1 / Dart 3.14.0. No production source edits, remote resources, Firebase operations, ELP commit/push or deployment. The three candidate product changes are isolated experiments, not approved release changes.

Evidence directory: `/tmp/elp-phase6.85ovkH/` (temporary, local, may be cleaned by OS); clone in `repo/`, complete candidate diff in `phase6-candidate.patch`, gate JSON and test logs as listed below.

| Case | WP / risk | Actual work and result |
|---|---|---|
| A | WP-03 / lightweight local bug | Whitespace-only SRT cue expected emptyText and unchanged original bytes. Added test failed before fix (actual cue incorrectly emitted). Changed existing parser predicate to trim().isEmpty without changing valid cue text. Full subtitle_engine_test 25 passed. Optional retrospective gate PASS, no architecture delta. a-red.log, a-green.log, a-gate.json. |
| B | WP-21 / cross-feature | Mini player time 3642000ms expected 01:00:42; existing formatting shows 60:42. Short duration test passed; long duration regression failed before fix. Reused/extracted existing history formatter into pure core/audio/playback_duration_format.dart; Library preserves unpadded hour style, history preserves padded hour style, mini player handles hours, other playbackTimeLabel consumers unchanged. Four test files 10 passed, including mini player resume position and playback call. Gate PASS_WITH_WARNINGS: two coupling growth warnings (library→core/audio 0→1, player→core/audio 11→13); justified shared pure helper, no reverse dependency, one clone pair removed. b-red.log, b-green.log, b-gate.json. |
| C | WP-03 / refactor | Stable cue sort duplicated in SubtitleAligner and SubtitleSynchronizer. Deliberately injected a bad shared-owner design, two reciprocal imports. All 25 subtitle tests passed, but Gate FAIL/exit 1, two NEW_CYCLIC_EDGE blockers, one new SCC. Corrected by moving pure comparator/sorted-copy helper into existing subtitle_models.dart, which both already import. Added start/end/id ordering and nonmutation test. 26 subtitle tests passed, Gate PASS/exit 0, one clone pair removed without new import edges. c-rejected.json/log, c-rejected-test.log, c-fixed.json, c-green.log. |

Aggregate final-gate.json: PASS_WITH_WARNINGS, 0 blockers, 2 reviewed warnings, 2 removed clone pairs; Dart files +1, lines -15, classes unchanged, executable declarations -1, unique import edges +3, SCC unchanged (4), layer candidates unchanged (46), exact clone pairs 19→17. Final focused suites: 26 subtitle + 10 duration/widget = 36 distinct passing tests; prior 25-test executions are repetitions, not additional unique tests. Full `flutter analyze --no-pub` in isolated clone: no issues (13.6s), git diff --check PASS. No real device UI/Golden review, full Flutter suite, or production deployment performed.

GitNexus original ELP index refresh succeeded (12.1s, 768 covered files match, 14,792 nodes / 39,070 edges / 612 clusters / 526 flows). Scoped CLI Impact tested on actual source: history _time 300 symbols, align 301, _sort 359 (tool risk CRITICAL); _formatDuration returned UNKNOWN, so original source verified explicitly. The original index is not a graph of the experimental changes. CodePilot code_intelligence_plan still reports WORKING_TREE_CHANGED_OR_UNATTESTED and falls back to source search; automatic managed graph route remains PARTIAL.

Acceptance: PASS for the current agent's practical local workflow, static ratchet, negative case rejection, correction and targeted tests. PARTIAL for general agent adoption: a separate fresh agent's automatic Skill loading/compliance was not independently exercised; no CI/hook installed; no independent graph routing attestation. This does not certify every future agent will follow guidance. Phase 6 candidates are not merged into main.

## 12. Phase 7 — Agent Governance Enforcement (2026-12-05)

**Implemented locally; CodePilot production Gateway deployment pending.**

Phase 6 adoption follow-up: after commit 3f5a43e, graph routing switched from stale/dirty fallback to standalone-provider probe. A GitNexus index reported current but impact savePosition returned an invalid symbol type/UID and 0 affected symbols. Full rebuild with --force --no-parse-cache restored the correct Method, 18 impacted symbols, 3 direct callers, 7 processes and 4 modules (38.1s). This is a reproducible incident, not a root cause diagnosis. A fresh Codex Agent independently read the engineering and UI Skills and discovered duplicated formatters, but the tool connection interrupted it before snapshot/gate completion. The isolated changes were never merged.

### Staged tree gate

`tool/architecture_commit_gate.py` computes an independent parent → candidate Git tree comparison from tracked, non-generated lib Dart blobs. It does not run the candidate tree's scripts, checkout filters, hooks or product code. The reviewed Phase 5 scanner/comparator is pinned to commit 3f5a43e227572a9ce19e0022724f3edcbf6ae007 and exact SHA-256 values. It materializes two isolated source snapshots; compares the original AST inventory using the existing comparator; returns an evidence object bound to parent HEAD, parent tree, candidate tree, scanner commit, source digests, blockers and warnings. Identical in-scope Dart trees skip scanning; any in-scope Dart modification is checked at commit, even low-risk UI changes. It does not substitute the historical baseline for a parent tree or require an agent-authored receipt. Exit 1 on a new blocking edge, 2 on missing/invalid dependencies or incomplete comparison; warning review remains the developer's responsibility.

`tool/install_architecture_governance.py` is an explicit owner setup command. It writes a create-only private runner and per-project policy in the CodePilot data directory, pins the Python/Dart runtime paths and package configuration SHA-256, and optionally installs a local pre-commit hook if there is no conflicting hooksPath or existing hook. It never replaces an incompatible owner file/hook, installs packages, changes Trust or deploys the Gateway. Review and reapprove pins after a dependency/runner update; do not automatically refresh the pin merely to pass. The command requires --project-id, --python, --dart, optional --owner-dir, --graph-node/--graph-cli pair and --install-native-hook. Use --help for exact options. All private config and generated hooks stay outside Git. Ordinary Git commits are now locally guarded for this ELP checkout; Git plumbing and explicit hook bypass are not protected by a pre-commit hook alone.

CodePilot source changes under Mac_Setup/src/git/governance.ts and workflow.ts add the same gate directly before commit-tree and recheck HEAD/index. Only the explicitly configured project ID/canonical root is opted in. Unconfigured projects retain existing behavior. CodePilot uses the owner-private runner bytes, verifies their hash, runs the exact tree gate, rejects invalid/failed evidence and returns the successful receipt. No repository-controlled command/policy is automatically executed. This is an engineering gate, not an anti-tampering sandbox for someone with arbitrary local execution rights. The new implementation is tested in an isolated compiled runtime, but the currently deployed Gateway does not yet use it.

### Graph semantic canary

The new CodePilot route adds a bounded source-grounded smoke probe for the ELP configured policy: provider status and revision/runner identity, savePosition method identity, incoming calls from PlayerViewModel._runAudioCommand and suspendForOriginalContext, nonzero impact with valid target, then final status recheck. A failed/unavailable canary falls back to scoped source search. Dirty metadata continues to use the existing conservative source route. This does not attest other edges, dynamic DI or runtime execution; a missing expected source anchor requires review rather than automatic mutation of expectations.

### Acceptance

- Existing ELP parent tree vs unchanged Dart tree: SKIPPED_NO_DART_CHANGE.
- Isolated real ELP modified comment-only Dart tree: PASS.
- Staged reciprocal imports between SubtitleAligner and SubtitleSynchronizer, then restored working-tree files: FAIL (2 new cyclic edges). Exact candidate tree 24c30cdce40b2e722c1b53810da29cde087431da. ELP main untouched.
- New CodePilot TypeScript compiler: PASS. 4 new integration/protocol tests PASS, 14 existing Git/Code Intelligence regression tests PASS. Wrong-tree receipt, runner change, scanner error, new blocker reject; valid receipt preserves unstaged content; unconfigured project path unchanged; mocked known-caller canary positive/negative.
- Real CodePilot applyGitCommit integration using actual ELP scanner in an isolated registered fixture: staged cycle rejected and HEAD unchanged; corrected comment-only staged tree a6277d1d3167bd72154432bb0fc9eb146c15379a passed and fixture commit 46a9619a0dcdd1fbc1ed47634cf4131b60179bb8 exactly matched the tree. No production commit.
- Real native git commit in isolated ELP clone rejected staged cycle and HEAD unchanged. Owner-private ELP policy/runner plus local pre-commit hook installed on actual ELP, directly invoked on unchanged index and returned SKIPPED_NO_DART_CHANGE.
- No product source edits, Firebase operations, push, release or Gateway restart. Candidate source changes and tests are uncommitted. No claim of universal agent compliance, CI enforcement, runtime correctness or deployed CodePilot guard. The original Phase 3 baseline remains immutable.

Evidence: temporary /tmp/elp-enforcement.kI5PO7 (positive.json, negative.json, hook-negative.log) and /tmp/codepilot-governance-test.qX4Vsv (tests2.log, regression.log, real-acceptance.log); these may be cleaned by the OS.

### Windows staged-tree verification

Git paths are compared as resolved native paths; scanner identities and source digests use POSIX repository-relative paths on all platforms. Python scanner processes use explicit UTF-8 and remain isolated. The reviewed scanner pin is now `a4ad6f494e9ce9e8bf49cf2be4cae8db40b63b12`; each scanner blob is checked against its SHA-256. Shallow clones must fetch the exact pinned commit if absent. On Windows run the staged-tree verifier with `python -I -X utf8 -B tool/architecture_commit_gate.py` and the existing required arguments. The Windows owner-private installer checks native NTFS ownership and DACL; a compatible CodePilot Gateway validates the same private policy and runner before automatic enforcement. Install via the owner-reviewed create-only installer with the registered project ID, real Python and Dart paths, and current package configuration. Do not weaken or silently skip those checks. A standalone staged-tree receipt is separate from a Gateway governance receipt. Existing owner installations must review and reapprove the updated runner and pins before replacement.

## 13. v2.0 — Clean Architecture V2（2026-12-27）

分支 `refactor/clean-architecture-v2` 保留上述 Phase 7 SHA-256 鎖定腳本與歷史 `baseline.json` 不變，新增快照 [baseline-v2.json](baseline-v2.json) 與非侵入式稽核工具 `tool/architecture_strict_audit.py`（同時涵蓋 Flutter 客戶端與 `firebase-functions/`）。

| 指標 | 重構前快照 | v2.0 (`baseline-v2.json`) |
|---|---:|---:|
| Dart 檔案／實體行數 | 392 / 75,185 | 426 / 74,590 |
| SCC 循環群組 | 5 | **0** |
| 分層候選總數 | 82 | **7**（4 處 `main_*` 組合根 + 3 處 Clipboard） |
| `core_to_feature` | 3 | **0** |
| `domain_outward_layer` | 4 | **0** |
| `repository_dependency_cross_feature` | 1 | **0** |
| `repository_dependency_same_feature` | 8 | **0** |
| `view_infrastructure_import` | 63 | **4**（僅 `main_native.dart` / `main_web.dart`） |
| 精確重複配對 / 結構相似群組 | 30 / 1 | **25 / 0** |
| `LocalDatabase` span | 1,299 | 125 |
| `FirebaseSyncRuntime` span / max_cx | 1,560 / 28 | 271 / 10 |
| `PlayerViewModel` span / max_cx | 1,542 / 102 | 710 / 23 |
| `SqliteMaterialRepository` span / max_cx | 1,990 / 33 | 895 / 14 |
| `FolderImportReconciler` max_cx | 94 | 15 |
| `_PlayerPageState` span / max_cx | 1,137 / 70 | 613 / 36 |
| `_LearningNotesPageState` span / max_cx | 1,465 / 113 | 1,110 / 46 |
| `_LearningNoteTileState` span / max_cx | 981 / 84 | 496 / 27 |
| `firebase-functions/index.cjs` 行數 | 608 | 149 |

重現指令：
```sh
python -B tool/architecture_strict_audit.py --snapshot docs/agent/architecture-health/baseline-v2.json
PYTHONDONTWRITEBYTECODE=1 python -m unittest discover -s tool -p "test_architecture*.py" -v
```
