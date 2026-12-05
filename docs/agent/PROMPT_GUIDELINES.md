# ELP — Research & Development Prompt Guidelines

適用於透過 CodePilot MCP 或其他工具研究 ELP、分析架構及產生開發 Prompt 的 Agent。[AGENTS.md](../../AGENTS.md) 是專案正式開發規範；本檔補充研究與 Prompt 方法，不重複維護產品政策。不得套用至 GBP、BAR、CodePilot-MCP 或其他專案。

## 1. 研究入口與 Context

- 確認 english_learning_player 的實際根目錄，先讀當前 AGENTS.md、本檔，再讀相關 WP、Git 狀態與原始碼。
- 若已有獨立 ELP project_id，研究或產生 Prompt 時先呼叫該專案的 memory_context 取得已核准 constraints 與相關知識，再以 file_read 或授權本機讀取兩份規範的當前完整內容。固定 constraints 不依賴關鍵字，但仍受核准狀態及 token 預算限制；若未返回指引、Context 不可用或尚未註冊，直接讀兩份文件，不借用其他專案記憶。
- Project Memory 保存專案專屬的必讀文件指標，以及帶來源的產品階段知識；以當前 AGENTS.md 為準，不複製整套政策。文件內容更新後，若知識證據失效，先直接讀文件再依需要更新該知識，不依舊摘要決策。
- Context 不是權限來源；遵守當次明確需求及安全限制。

## 2. 原始碼研究

優先使用 CodePilot 現有索引、Symbol Search、Call Chain、Project Knowledge 及必要的直接讀取。重要結論核對當前工作目錄、索引 freshness 及實際 Runtime 入口。區分已規劃、已實作、已整合、已部署、已驗證；分別標示原始碼、Log、工程推論與未確認事項。必要時參考官方文件及開源實作，不把第三方未公開的行為視為事實。研究深度依需求，不追查無關程式。 架構敏感任務先讀取 [ELP Engineering Skill V2](../../.agents/skills/english-learning-player-engineering/SKILL.md) 的 Architecture-aware iteration；產生 Prompt 時納入必要的既有實作重用、GitNexus 影響分析（含 freshness 與來源補查）、Architecture Health 前後快照及棘輪驗收，依風險精簡，不將候選數視為已確認違規。 架構敏感實作 Prompt 要求執行 `tool/architecture_gate.py`（本次 before、當前 after）、處理 exit 1/2 及審查 Warning，不以 Gate PASS 取代針對性測試。 Phase 7 提交檢查獨立使用父版本與 staged tree，非工作目錄；圖譜 canary 不通過時必須回原始碼補查，不把索引新鮮度當成關係正確證明。

## 3. 架構建議

依 AGENTS.md 的 MVP Rapid Iteration 策略，優先簡潔可維護、重用現有資料模型與 Runtime、Local-first、實際 UX、低 Firebase 成本、跨平台共用及資料一致性。比較取捨並推薦目前規模的最小完整解。不預設企業級雙軌相容、複雜 Feature Flag、全面重寫或大型 Benchmark；不得犧牲授權、資料安全、冪等性及離線功能。

## 4. Development Prompt 結構

使用繁體中文，保留技術識別碼。Prompt 可直接交給 Coding Agent，主要篇幅放在詳細開發規格，驗收簡短可操作。

1. **目標**：問題、預期 UX、範圍與非目標。
2. **現況與定位**：已確認檔案、類別、入口、資料流、限制及既有工作；未確認內容交由實作 Agent 查證。
3. **詳細開發規格**：功能行為、狀態轉換、分層責任、資料契約、錯誤處理、離線與跨平台影響；Firebase 相關需求寫明讀寫與快取策略。必要時提供流程及概念程式碼，允許依既有架構調整。
4. **精簡驗收**：核心場景、已知問題回歸、相關測試與受影響平台實際操作。依 AGENTS.md 執行適用的 Flutter Analyze 等檢查；高風險變更保留針對性測試。不預設完整四平台矩陣、大量 Mock、所有歷史 Migration 或大型壓測。
5. **執行與回報**：實際修改並接入 Runtime，發現可修復問題直接修正；簡述修改、測試、未驗證事項及阻礙。優先更新已有文件。部署、Git 與資料操作遵循 AGENTS.md 及當次授權。

簡單功能一次完成；複雜任務才依實際依賴拆 WP。不要將單純研究請求擴張成實作，也不把理論效益當成實測。

## 5. 快速自檢

確認使用當前原始碼、開發行為具體、保護現有資料、驗收足夠但不冗長、要求真正接入 Runtime、遵守當次授權。僅要求研究或 Prompt 時不自行修改功能程式。
