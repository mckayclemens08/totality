# Final Review — Step 2: Ask Totality Fixes & LoRA Retrain

- **Branches compared:** `claude/ask-fixes` (`f7441354`) vs `agy/ask-fixes` (`ce309ee4`), against `main` (`a027fd59`)
- **Final branch:** `claude/final-ask`

## Confirmed issues in `claude/ask-fixes`

1. **`App/Totality/AppAIToolBridge.swift:547-549` (Important — Reader zero-hit fallback):** When `reader.askSearch` is triggered by an explicit search phrase (e.g., `"mentioning xylophone"`) and returns zero matches, `!hits.isEmpty` skips filtering and returns unfiltered top Reader items. Fixed via `ReaderModel.askSearchQuery(_:)` + checking `hasQuery || !hits.isEmpty` so an explicit search with zero hits returns `[]`.
2. **`Sources/TotalityAI/Model/AIModel.swift:1025-1033` (Important — `choose` outside-mailbox check):** `choose(messageID:choiceID:)` checks `grantedProposeModules.contains(...)` instead of `mayApprove(_:)`, allowing a revoked outside-mailbox reply candidate to promote to `proposal` or `plan` (even though `approve()` later stops execution). Fixed by checking `mayApprove(choice)` and `mayApprove($0)`.
3. **`Sources/TotalityGroups/Model/GroupsModel+Calendar.swift:92-112` (Important — `closeCalendar` cleanup):** `closeCalendar()` omits clearing `askReview`, `showAskReview`, and `modelSettings`, leaving stale draft/callback state across close/account switches. Fixed and tested.
4. **`Sources/TotalityAI/Model/AIEngine.swift:455,469` (Important — `"bookmark"` → `"book"` scope leak, also missed in `review-codex-by-agy.md`):** `LocalOpenModelEngine.modulesMatching(_:)` matches `"book"` as a substring inside `"bookmark ..."`, adding `.reader` even on plain Web bookmark requests. Fixed by skipping `.reader` when `"bookmark"` triggered only via `"book"` substring without whole-word `"book"` or other Reader terms.
5. **`Sources/TotalityAI/Model/AIPlanner.swift` (`AIDateResolver`) (Important — `"this afternoon"` / `"noon"`):** `"afternoon"` lacked default-hour handling and `"noon"` matched inside `"afternoon"` as a substring. Fixed using word-boundary `/\bnoon\b/`, `/\bmidnight\b/`, and explicit `"morning"` (`9`) / `"afternoon"` (`14`) handling.
6. **`Sources/TotalityAI/Model/AIStepResolver.swift:75` (Nit — URL punctuation capture):** `/https?:\/\/[^\s<>"”]+/` captures trailing `.`, `,`, `;`, `!`, `?`, or `)`. Fixed with `AIStepResolver.webURL(in:)`.
7. **`Sources/TotalityGroups/Model/GroupsModel.swift:3` & `Views/GroupAskView.swift` (Nit — UI import in model & settings prominence):** Imported `SwiftUI` solely for `AnyView` `modelSettings`, and showed `"Open model settings"` at low prominence for all failures. Replaced with `GroupModelSettingsProvider` property injection on `GroupsModel.modelSettings` (wired in `RootView`) and prominent button styling on `SourceAnsweringError.unavailable`.
8. **`Sources/TotalityGroups/Model/GroupsModel+Agents.swift:369-372` (Nit — case-sensitive username check):** `membersForReview` lowercases parsed names but compared against raw `available.map(\.username)`. Fixed with `.lowercased()`.
9. **`docs/checks/ask-totality.md` (Nit — stale schema text):** Earlier section still described 17 tools and unresolved future names alongside the 21-tool summary at the bottom. Updated to reflect the 21-tool schema.

## Confirmed issues in `agy/ask-fixes`

1. **`App/Totality/AppAIToolBridge.swift:283-285` (Blocker — HealthKit weigh-in exposure):** `totalityHealthSelection()` includes `health.weighIns.last` without checking `access.allows(.appleHealth)`.
2. **`Sources/TotalityAI/Model/AIEngine.swift:455,469` & `AIPlanner.swift:117` (Important — `"bookmark"` → `"book"` scope leak):** Same `.reader` substring leak for bookmark queries.
3. **`Sources/TotalityAI/Model/AIStepResolver.swift:187-189` (Important — `find_time` stub & missing Groups tools):** Replaces the three Groups tools (`find_group_time`, `request_group_update`, `ask_group_sources`) with a no-op `find_time` step that discards its arguments.
4. **`App/Totality/AppAIToolBridge.swift:333-346,491-508,534-544` (Important — Weather/Hiking/Messages truncation):** Appends 10-day forecast after hours/alerts under the 360-char general budget, drops trails behind recorded hikes, and limits recent Messages lines unless previously selected.
5. **`App/Totality/AppAIToolBridge.swift:767-772` & `Sources/TotalityWeb/Model/WebModel.swift:508-522` (Important — silent Undo failure):** Calls nonthrowing `WebModel.remove` so failed vault writes report Undo as succeeded.
6. **`docs/checks/run-2026-12-20-agy-log.md:15` (Important — test count overstatement):** Reports 219 Groups tests as passed when 208 passed and 11 live tests were skipped.
7. **`~/Development/totality-lora/agy-run/` LoRA (Important):** Trained on 19 tools (`find_time`) instead of the 21-tool schema and lacked a `llama.cpp` Q4_K_M GGUF comparison.

## Cross-review items rejected or qualified

- **`review-codex-by-agy.md` #4 (`AIModel.swift` `turnEverythingOff()` order):** Not reverted; revoking standing group sharing before awaiting `saveGrantChange` fails closed and is safer than leaving sharing active on a transient save failure.
- **`review-codex-by-agy.md` missed `"bookmark"` → `"book"` in `claude/ask-fixes`:** Both branches shared this substring leak in `LocalOpenModelEngine.modulesMatching`; fixed on `claude/final-ask`.

## Decision & LoRA selection

**Winner:** **`claude/ask-fixes` + targeted fixes and three improvements from `agy/ask-fixes`** (`GroupModelSettingsProvider`, `SourceAnsweringError.unavailable` settings button emphasis, and `AIDateResolver` `"afternoon"`/`\bnoon\b` handling).

**LoRA comparison (final arbitration benchmark using `llama-server`, pinned Q4_K_M base + 21-tool GBNF grammar, on 30 older-tool and 32 new-tool rows from `data-groups/test.jsonl`):**

| Adapter | `old30` right tools | `old30` exact | `new32` right tools | `new32` exact |
|---|---:|---:|---:|---:|
| `v1` (`ask-plan-1.5b-lora.gguf`) | 24 / 30 (80.0%) | 16 / 30 (53.3%) | 32 / 32 (100.0%) | 0 / 32 (0.0%) |
| `codex-peft600` (`peft-600/groups.gguf`) | **26 / 30 (86.7%)** | **24 / 30 (80.0%)** | **32 / 32 (100.0%)** | **30 / 32 (93.8%)** |

Codex review of `claude/final-ask` also flagged 4 important issues (since fixed and covered by tests): outside-mailbox `accountID` missing from `watch_reply`, `"ask .+ about"` triggering all unrelated granted modules on ambiguous group queries like `"Ask Band about lunch"`, `chat.lastMessage` preview fallback bypassing `SharedContentLink` exclusion, and `LlamaRunner` suffix truncation dropping system instructions when prompts exceed context budget.

`codex-peft600` beats `v1` on both existing tools and the 4 new tools, and Antigravity's `qwen15b-agy` lacks the 3 Groups tools. Ship `peft-600/groups.gguf` as `Sources/TotalityAI/Resources/ask-plan-1.5b-lora.gguf` and pin its SHA-256 (`e1faa79d...c4c69`) in `PlanAdapter`.
