---
title: "Focused impact queries and TypeScript receiver calls progress"
doc_type: "progress_log"
lifecycle: "completed"
status: "completed"
agent_action: "historical_reference_only"
updated: "2026-12-26"
---

# 043: Focused Impact Queries And TypeScript Receiver Calls Progress

Progress log for
[Plan 043](../plans/043_focused_impact_queries_and_typescript_receiver_calls.md).

## Preconditions, Operator Priority Decision, And Plan Readiness Gate

| Item | State |
| --- | --- |
| Starting revision | `49f503b` on `dev`, clean working tree |
| Operator priority decision | On 2026-12-23 the operator assigned Plan 043 to run Stage 0 on `AISymphony` and proceed through implementation in local commits for independent review ahead of [Plan 017](../plans/017_adoption_baseline_and_priority_selection.md). Recorded in `MEMORY.md` per the [roadmap](../design/001_project_roadmap.md#ordering-and-promotion); Plan 017 retains ownership of the broad multi-corpus adoption baseline. |
| Toolchain & installed binary | `./scripts/check-zig-version.sh`: Zig `0.17.1` matches [`.zigversion`](../../.zigversion). Installed preview binary: Homebrew `semidx-mcp 0.2.0` (`released_at: 2026-12-22`, default `candidate_budget: 100000`, `evidence_text.enabled: false`). |
| TypeScript & runtime oracles | `tsc 5.9.3` (`strict: true`, `noEmit: true`), `Bun 1.5.0` (macOS arm64), `tree-sitter-typescript` `v0.23.2` (`f975a62`). |
| Plan Readiness Gate | Passed. Scope, non-scope, constitutional boundaries ([ADR 003](../adr/003_reject_name_match_assertions.md), [ADR 014](../adr/014_distinguish_snapshot_analysis_from_working_copy_sync.md), [ADR 027](../adr/027_explain_impact_with_bounded_call_paths.md), [ADR 032](../adr/032_add_minimal_typescript_frontend.md)), Stage 1 request/outcome contract, Stage 2 successor ADR ([ADR 034](../adr/034_typescript_same_class_private_this_calls.md)), and commit separation (Stage 0, Stage 1, Stage 2) are explicit. Drift targets (`docs/mcp/local_preview.md`, `docs/spec/capability_matrix.md`, `SPEC.md`, `MEMORY.md`, and `docs/adr/README.md`) are identified per stage. |

## Stage 0: Freeze The Baseline And Rule

Status: **completed** (2026-12-23).

### Frozen Corpora (`AISymphony` at `7bbe3b7`)

Both corpora come from `AISymphony` commit `7bbe3b7` with no uncommitted edits
to tracked files. They are frozen separately so untracked scanner inputs are
accounted for and clean-archive replays remain reproducible from Git alone:

| Corpus | `source_state_id` (`semidx-source-state-v3`) | Units (`current` / `total`) | By language | Scanner difference & diagnostics | Initial `semidx_sync` wall time (context) |
| --- | --- | --- | --- | --- | --- |
| `working_copy_7bbe3b7` | `e84e82af9deaefce182271ab24c3db9c38ead7b65abf1b1e753b48ccee847e5f` | `164 / 164` (`0` pending, `0` stale) | `93` Elixir, `71` TypeScript | 147 tracked units plus 17 gitignored units under non-excluded `data/` (`4` Elixir, `9` TypeScript) and `tmp/` (`4` TypeScript); `0` `analysis_failed`, `248` `unsupported_construct`, `29` `confirmed_absence` | `250.3 ms` (cold process after startup scan on Apple M-series macOS, installed `0.2.0` over stdio) |
| `clean_archive_7bbe3b7` (`git archive 7bbe3b7`) | `af2521b3df23fa37d891d35247027dae6f2c6b104285de59476cc88220889073` | `147 / 147` (`0` pending, `0` stale) | `89` Elixir, `58` TypeScript | Tracked files only; `0` `analysis_failed`, `218` `unsupported_construct`, `20` `confirmed_absence` | `148.8 ms` (same host, binary, and stdio driver over fresh temporary directory) |

The 17 gitignored units in `working_copy_7bbe3b7` do not touch `vscode/src/*` or
`lib/ai_symphony/backlog/*`; every graph answer, hop count, inspected-candidate
count, incoming fact count, and unresolved reason across all four frozen cases
below is identical on both corpora (structured response byte sizes differ by at
most 5 bytes solely because 4-digit entity/assertion IDs shift by `+133` /
`+1066`).

### Source Oracles, Forbidden Edges, And `0.2.0` Baseline Measurements

Baseline tool sequence per case (after one session `semidx_sync`):
`semidx_find_definitions` (`from`) + `semidx_find_definitions` (`target`) +
`semidx_call_path` (`3` graph-reading calls / `3` preflight scans for path-only;
`+1` `semidx_references(direction: "incoming")` = `4` graph-reading calls / `4`
preflight scans when also collecting target callers and `unresolved_mentions`).

| Case | Hand-verified source oracle (`7bbe3b7`) | Forbidden edges | `0.2.0` baseline graph outcome | Graph-reading calls & preflight scans (after `semidx_sync`) | Structured response bytes (`working_copy` / `clean_archive`) | Necessary targeted source reads after MCP | False facts |
| --- | --- | --- | --- | --- | --- | --- | --- |
| `C1` Direct calls (`rebuild` → `levels`) | `rebuild` (`vscode/src/backlogGraphView.ts:191-246`) calls `layoutPoints` at lines `204` and `207`; `layoutPoints` (`backlogGraphView.ts:155-168`) calls `levels` at line `157`, imported from `./backlogGraphLayout` (`vscode/src/backlogGraphLayout.ts:24-52`). | No direct `rebuild → levels` edge; no call to unreferenced exports. | `found` (`2` `CALLS / fact` hops: `backlogGraphView.ts:204` → `layoutPoints`, `backlogGraphView.ts:157` → `levels`; `59` inspected candidates; `1` incoming `CALLS / fact` on `levels`, `0` `unresolved_mentions`). | `3` calls / `3` scans (path only); `4` calls / `4` scans (path + incoming refs) | `3,853 B` / `3,849 B` (path only); `5,329 B` / `5,324 B` (with incoming refs) | `0` reads to prove reachability (`2` narrow range reads only if inspecting body logic) | `0` |
| `C2` Receiver call (`Backend.request` → `Backend.start`) | `class Backend implements vscode.Disposable` (`vscode/src/extension.ts:20-101`) declares `private start()` (`lines 27-83`) and `request(...)` (`lines 85-96`); line `86` executes `const child = this.process \|\| this.start();`. | `this.backlogChanged()` at `extension.ts:46` (constructor parameter property `private backlogChanged: () => void` on line `25`), `this.output.appendLine(...)`, `this.pending.*`, `this.process?.stdin.end()`, and `service.request(...)` must remain `unresolved`. | Both methods indexed `current` (`container_path: ["Backend"]`). `semidx_call_path`: `no_path` (`10` inspected candidates), `unresolved_example` naming `{name: "start"}` at `vscode/src/extension.ts:86`. `semidx_references` on `Backend.start`: `0` incoming facts, `1` `unresolved_mentions` entry from `Backend.request` (`line 86`). | `4` calls / `4` scans | `3,416 B` / `3,413 B` (path only); `4,991 B` / `4,987 B` (with incoming refs) | `1` narrow read (`vscode/src/extension.ts:20-96`) to confirm `this` is `Backend` and `start` is its `private` method | `0` |
| `C3` Reloadable function (`rebuild` / `layoutPoints` → `positions`) | `layoutPoints(place: typeof positions, focus: string)` (`vscode/src/backlogGraphView.ts:155`) calls parameter `place(...)` at lines `159` and `161`. `rebuild` passes `placeNodes` (`let placeNodes = positions`, mutated by `replaceLayout` at line `180` via dynamic `await import(uri)`) at line `204`, and fallback `positions` (`backlogGraphLayout.ts:54`) at line `207`. | No `CALLS / fact` from `layoutPoints` or `rebuild` to `positions` (neither `typeof positions` nor passing `positions` as a value argument establishes a static direct call). | `semidx_call_path(rebuild → positions)`: `no_path` (`145` inspected candidates; first BFS `unresolved_example` is `{name: "has"}` at `backlogGraphView.ts:194`). `layoutPoints` keeps `CALLS / fact` to `levels` (`line 157`) and `filter` (`line 158`), while both `place(...)` calls (`lines 159, 161`) stay `unresolved` (`bound by a parameter or local declaration`). `positions` has `0` incoming `CALLS` facts and `0` `unresolved_mentions`. | `4` calls / `4` scans | `4,549 B` / `4,546 B` | `1` read (`vscode/src/backlogGraphView.ts:40-43,155-210`) required to trace the mutable `placeNodes` / `place` callback flow | `0` |
| `C4` Protocol boundary (`AISymphony.Backlog.Graph.notify/1` → `registerBacklog`) | Elixir `notify/1` (`lib/ai_symphony/backlog/graph.ex:110-112`) writes `JSON.encode!(%{symphony: true, event: "backlogChanged"})` to stdout; TypeScript `Backend.start` (`vscode/src/extension.ts:45-46`) matches `reply.event === "backlogChanged"` and calls `this.backlogChanged()`, firing `backlogChanged.fire()` (`line 163`) into `registerBacklog` (`vscode/src/backlog.ts:227-235`). | No graph edge by matching the string or identifier `"backlogChanged"` across Elixir and TypeScript ([ADR 003](../adr/003_reject_name_match_assertions.md); deferred to [Idea 015](../ideas/015_cross_language_edges.md)). | `semidx_call_path(notify → registerBacklog)`: `no_path`. `registerBacklog` has `1` incoming `CALLS / fact` from `activate` (`vscode/src/extension.ts:170-173`) and `0` `unresolved_mentions`. Cross-process JSON event boundary remains a graph gap requiring targeted search/reads. | `4` calls / `4` scans | `5,091 B` / `5,090 B` | `2` reads (`lib/ai_symphony/backlog/graph.ex:110-112` and `vscode/src/extension.ts:45-47,160-174`) after text search for `"backlogChanged"` | `0` |

### Stage 0 Compiler And Runtime Oracle Probes (`tsc 5.9.3`, `Bun 1.5.0`)

Executed in an isolated temporary directory outside all indexed repositories
([TypeScript oracle policy](../agent-policy/tooling.md#typescript-frontend-addendum)):

| Probe | Construct | `tsc 5.9.3` (`strict: true`) | `Bun 1.5.0` runtime | Consequence for [ADR 034](../adr/034_typescript_same_class_private_this_calls.md) |
| --- | --- | --- | --- | --- |
| `P1` | `class Backend implements Disposable` with fields, `constructor(private cb: () => string)`, `private start()`, and `request()` calling `this.process \|\| this.start()` | Pass | `"started"` | Admitted: type-only `implements`, unrelated named fields, and `constructor` are allowed when `start` is a unique `private` instance `method_definition`. |
| `P2` | Nested `arrow_function` `const f = () => this.start()` inside an instance method | Pass | `"base"` | Admitted: arrow functions share the enclosing method's lexical `this` binding. |
| `N1` | `class Sub extends Base` redeclaring `private start()` | Fail (`TS2415`) | — | TypeScript forbids subclasses from redeclaring a base `private` property, preventing valid TS override of `private start()`. |
| `N2` | `class Sub extends Base` declaring `public start()` | Fail (`TS2415`) | — | Same `TS2415` protection against public override of a base `private` method. |
| `N3` | External mutation `new Base().start = ...` outside `Base` | Fail (`TS2341`) | — | External TypeScript callers cannot access or overwrite a `private` method without breaking typechecking. |
| `N4` | Unbound method extraction `const fn = new Base().request; fn()` | Pass | Throws `TypeError` (`this` is `undefined`) | Matches [CORE.md](../../CORE.md#calls) and [ADR 027](../adr/027_explain_impact_with_bounded_call_paths.md): `CALLS` records static declaration invocation evidence; unbound extraction or untyped JS `.call(...)` is runtime dispatch outside static resolution. |
| `N5` | Nested `function() { return this.start(); }` inside a method | Fail (`TS2683`: implicit `any` `this`) | — | Rejected: `function_expression`, `function_declaration`, and generators create an independent `this` scope. |
| `N6` | Nested object-literal method `const obj = { start() { return "obj"; }, run() { return this.start(); } }` inside `Base.viaObj()` | Pass | `"obj"` (calls `obj.start`, **not** `Base.start`!) | Rejected: any `method_definition` inside an `object` literal introduces an independent `this` scope and must clear lexical `this` eligibility. |
| `N7` | Explicit `this` parameter `request(this: { start(): string })` invoked via `.call({ start: () => "other" })` | Pass | `"other"` | Rejected: any explicit `this` parameter on caller or target withholds Rule 5. |
| `N8` | Intra-class mutation `this.start = () => "mutated"` | Pass | `"mutated"` | Rejected: any assignment, update, `delete`, or dynamic `this[k]` / `Object.assign(this, ...)` targeting `.start` anywhere in the unit withholds Rule 5. |
| `N9` | Constructor parameter property `constructor(private backlogChanged: () => string)` called via `this.backlogChanged()` | Pass | `"param_cb"` | Rejected: parameter properties and fields are mutable instance values, not ordinary `method_definition`s (`C2` control in `Backend.start`). |
| `N10` | Optional-chained `this?.start()` | Pass | `"base"` | Rejected by Stage 2 scope: optional chaining on receiver or call (`?.`) stays `unresolved`. |

### Expected Stage-By-Stage Improvement

- **Stage 1 (`semidx_impact`):** Reduces cold two-endpoint impact verification
  (plus target incoming facts and unresolved candidate mentions) from **4 MCP
  calls and 4 preflight scans** (`3` calls / `3` scans for path-only) to **1 MCP
  call and 1 preflight scan** after `semidx_sync`, with no `snapshot.token`
  round-trip and target-name preference on `no_path` unresolved examples. Graph
  facts do not change (`C1` `found`, `C2`–`C4` `no_path`).
- **Stage 2 ([ADR 034](../adr/034_typescript_same_class_private_this_calls.md)):**
  Converts `C2` (`Backend.request` → `Backend.start` at `vscode/src/extension.ts:86`)
  from `no_path` / `unresolved` into a 1-hop `CALLS / fact` in both
  `semidx_impact` and `semidx_call_path`, while keeping `this.backlogChanged()`,
  `C3` (`place(...)`), and `C4` (`backlogChanged` Elixir-to-TypeScript event)
  unresolved with `0` false facts.

## Stage 1: Compose A Bounded Impact Answer

Stage 1 accepted at `7d9fcf9` after two review fix cycles (2026-12-26).

### Implementation And Verification

- Code commit: `90eb1e7` (*Implement experimental semidx_impact MCP query (Plan 043 Stage 1)*) in `src/mcp/call_path.zig`, `src/mcp/tools.zig`, `src/mcp/root.zig`, `tests/mcp_call_path_test.zig`, and `tests/mcp_smoke_test.zig`.
- Added experimental `semidx_impact` (`target` required `{path, name, line?}`, `from` optional `{path, name, line?}`, `max_hops`, `limit`, `mention_limit`, `max_response_bytes`), reusing the single preflight scan per request (`preflight_scans` and `call_path: {enabled, candidate_budget}` exposed in full `semidx_health`), deduplicating repeated entity metadata while preserving distinct call sites, prioritizing `CALLS` before `REFERENCES`, labeling `candidate_unresolved_mentions` as `candidate: true`, preferring target-name-matching `unresolved_example` on `no_path`, and enforcing whole-proof byte budgets.
- Updated `docs/mcp/local_preview.md`, `docs/spec/capability_matrix.md`, `SPEC.md`, and `MEMORY.md` to match the implemented discovery and tool surface.
- Plan model recommendations commit: `c1b63cc` (*Add Stage 1 and Stage 2 model recommendations to Plan 043*).

Exact commands and outcomes:

| Command | Outcome |
| --- | --- |
| `./scripts/check-zig-version.sh` | Passed (`Zig version 0.17.1 matches semidx target`) |
| `zig fmt --check build.zig build.zig.zon src tests` | Passed |
| `zig build test-mcp --summary all` | Passed (`20/20 steps succeeded; 140/141 tests passed (1 skipped)`) |
| `zig build --summary all` | Passed (`22/22 steps succeeded`) |
| `zig build test --summary all` | Passed (`31/31 steps succeeded; 11/11 tests passed`) |

### `AISymphony` `7bbe3b7` Stage 1 Replay (`clean_archive_7bbe3b7`)

By 2026-12-26 the live `AISymphony` checkout had advanced from `7bbe3b7` to
`0056991` (clean working tree), so the frozen Stage 1 replay ran against a
fresh `git archive 7bbe3b7` extraction (`source_state_id`:
`af2521b3df23fa37d891d35247027dae6f2c6b104285de59476cc88220889073`, `147`
current units: `89` Elixir, `58` TypeScript) using the debug `zig-out/bin/semidx-mcp`
Stage 1 binary (`call_path: {enabled: true, candidate_budget: 100000}`).
Because `semidx_health` itself increments `preflight_scans` once, each
`semidx_impact` call accounted for `1` preflight scan (`delta 2 - 1`).

| Case | `0.2.0` baseline (calls / scans / bytes) | Stage 1 `semidx_impact` (calls / scans / bytes) | Stage 1 outcome & parity | Context time |
| --- | --- | --- | --- | --- |
| `C1` (`rebuild` → `levels`) | `3` / `3` / `3,849 B` (path only); `4` / `4` / `5,324 B` (with incoming refs) | `1` / `1` / `3,222 B` | `found`, `2` hops, `59` inspected, `1` incoming `CALLS / fact`, `0` candidate mentions, `budget_exhausted: false` | `8.2 ms` |
| `C2` (`Backend.request` → `Backend.start`) | `4` / `4` / `4,987 B` | `1` / `1` / `2,787 B` | `no_path`, `10` inspected, `unresolved_example` `{name: "start"}` at line `86` (`unresolved_example_matched_target_name: true`), `1` candidate mention, `budget_exhausted: false` | `7.7 ms` |
| `C3` (`rebuild` → `positions`) | `4` / `4` / `4,546 B` | `1` / `1` / `2,385 B` | `no_path`, `145` inspected, `unresolved_example` `{name: "has"}` at line `194` (`unresolved_example_matched_target_name: false`), `0` incoming facts, `0` candidate mentions, `budget_exhausted: false` | `8.0 ms` |
| `C4` (`notify` → `registerBacklog`) | `4` / `4` / `5,090 B` | `1` / `1` / `2,974 B` | `no_path`, `2` inspected, `1` incoming `CALLS / fact`, `0` candidate mentions, `budget_exhausted: false` | `7.7 ms` |

Across all four frozen cases, `semidx_impact` reduced graph-reading calls and
preflight scans from `4` (`3` path-only) to **`1`**, reduced structured
response bytes by **39%–48%**, required no `snapshot.token` round-trip, and
preserved exact graph parity with the `0.2.0` baseline. On `C2`, the
target-name-preferring `unresolved_example` directly surfaced `start` at
`vscode/src/extension.ts:86` with `unresolved_example_matched_target_name: true`.
The Stage 1 debug binary took `2,335.2 ms` for initial `semidx_sync` (debug
build, unoptimized).

### Independent Stage 1 Review

Reviewed revision `2a13020`, including code commit `90eb1e7`. Acceptance is
**blocked**, with zero review fix cycles completed.

1. **P2, open.** The response budget can be reported as available after the
   tool exceeds it or omits evidence. On frozen case C3,
   `max_response_bytes: 1800` produces `no_path` and
   `unresolved_example_omitted: true` with `budget_exhausted: false`.
   With an indexed `probe.ts` and a missing target with a 4,096-byte name,
   `max_response_bytes: 128` emits 4,568 structured bytes and again reports
   `budget_exhausted: false`. The unresolved-target branch writes the locator
   with no budget check, and the negative witness omission does not update
   the shared budget state
   ([locator and budget handling](../../src/mcp/tools.zig#L3299),
   [witness handling](../../src/mcp/tools.zig#L3365)).
   Bound locator output and mark evidence omitted for budget reasons in the
   shared budget state. Cover both cases over stdio.
2. **P2, open.** The [MCP reference](../mcp/local_preview.md#focused-impact)
   promises that impact responses contain no source text. With the source-text
   startup opt-in, impact renders resolved definitions, incoming facts and
   candidate mentions via the shared renderer that adds `source_text`
   ([locator rendering](../../src/mcp/tools.zig#L3160),
   [shared renderer](../../src/mcp/tools.zig#L1198)).
   The default has source text disabled. Keep the documented metadata-only
   behavior and add an opt-in regression case at the MCP boundary.

Independent checks used Zig `0.17.1`. `zig fmt --check build.zig build.zig.zon
src tests`, `zig build test-mcp --summary all` (20/20 steps), and
`zig build test --summary all` (31/31 steps) passed, with some test results
reused from the Zig cache. `zig build preview-gate --summary failures`
exited successfully, including the repository-copy recovery check at 32
one-shot and 32 sticky allocation failure points. A stdio replay using a
fresh `git archive 7bbe3b7`
confirmed all four outcomes, the whole two-hop proof for C1, the `start`
example for C2, and four preflight scans versus one in each case. It also
confirmed invalid-path and stale-graph refusals. An independent TypeScript
edit probe removed the only call to a target. After sync, `no_path` and zero
incoming calls matched a fresh index. Restoring the call recovered the
original result and source state.

| Criterion | Score | Evidence |
| --- | --- | --- |
| Semantic correctness | 1 | Exact proof and scoped negatives on the frozen cases, with the two MCP response contract discrepancies above. |
| Supported coverage | 2 | Four frozen cases plus the committed locator, ambiguity, and whole-proof stdio tests. |
| Incremental equivalence | 2 | Stale refusal, sync, fresh-index comparison, and restore on the targeted TypeScript fixture. |
| Failure handling | 1 | Invalid locators and drift are refused. Byte-budget exhaustion can be reported inconsistently. |

Stage 2 also requires accepted [ADR 034](../adr/034_typescript_same_class_private_this_calls.md).
Its status at review is `proposed`.

### Stage 1 Review Fix Cycle 1

Status: **fixed, awaiting independent re-review** (2026-12-26).

1. **Finding 1 (P2, fixed).** `src/mcp/tools.zig` now sets
   `ctx.max_response_bytes = max_bytes` before rendering locators, bounds
   echoed `locator.path` and `locator.name` via `utf8Prefix` (at most `256`
   bytes per field, shrunk further when remaining `max_response_bytes` is
   tighter) with `locator.truncated: true` and `ctx.budget_exhausted = true`,
   marks `ctx.budget_exhausted = true` and emits `narrowing_hints` on the
   early-return unresolved-target branch when over budget, and sets
   `ctx.budget_exhausted = true` plus `omitted_by_budget.unresolved_example: 1`
   whenever `unresolved_example_omitted: true`.
2. **Finding 2 (P2, fixed).** `impactChecked` in `src/mcp/tools.zig` disables
   `ctx.evidence_text` for the entire call and restores it with `defer`, so
   every branch of `semidx_impact` omits `source_text` even when the server is
   started with `--allow-evidence-text`, while all other MCP tools keep their
   existing opt-in behavior.

Updated `docs/mcp/local_preview.md` to document bounded locator echo and
`omitted_by_budget.unresolved_example`. Added two MCP stdio regression tests in
`tests/mcp_call_path_test.zig`:

- `semidx_impact over stdio reports budget exhaustion for omitted examples and oversized locators`
- `semidx_impact over stdio omits source_text even with --allow-evidence-text while other tools keep opt-in`

Before/after comparison on clean `git archive 7bbe3b7` (`AISymphony`):

| Case | Before (`2a13020`) | After fix |
| --- | --- | --- |
| `C1` (`rebuild` → `levels`, default `32000`) | `3,222 B`, `found` (`2` hops), `budget_exhausted: false` | `3,222 B`, `found` (`2` hops), `budget_exhausted: false`, `source_text` absent |
| `C3` (`rebuild` → `positions`, default `32000`) | `2,385 B`, `no_path`, `unresolved_example` `has`, `budget_exhausted: false` | `2,385 B`, `no_path`, `unresolved_example` `has`, `budget_exhausted: false` |
| `C3` (`rebuild` → `positions`, `max_response_bytes: 1800`) | `unresolved_example_omitted: true`, `budget_exhausted: false` | `2,020 B`, `no_path`, `unresolved_example_omitted: true`, `budget_exhausted: true`, `omitted_by_budget.unresolved_example: 1`, `narrowing_hints` present |
| Missing 4,096-byte target name (`max_response_bytes: 128`) | `4,568 B`, `budget_exhausted: false` | `574 B`, `not_found`, `locator.truncated: true` (`path: ""`, `name: ""`), `budget_exhausted: true`, `narrowing_hints` present |
| `--allow-evidence-text` (`C1`, `C2`, and `semidx_find_definitions`) | `semidx_impact` emitted `source_text` on resolved definitions, incoming facts, and candidate mentions | `semidx_find_definitions`: `source_text` present (`true`); `semidx_impact` `C1` and `C2`: `source_text` absent (`false`) |

Verification commands and outcomes:

| Command | Outcome |
| --- | --- |
| `./scripts/check-zig-version.sh` | Passed (`Zig version 0.17.1 matches semidx target`) |
| `zig fmt --check build.zig build.zig.zon src tests` | Passed |
| `zig build --summary all` | Passed (`22/22 steps succeeded`) |
| `zig build test-mcp --summary all` | Passed (`20/20 steps succeeded; 142/143 tests passed (1 skipped)`) |
| `zig build test --summary all` | Passed (`31/31 steps succeeded; 13/13 tests passed`) |

#### Independent Re-review

Reviewed fix `b3e6f23` on checkout `88f3a52`. One review fix cycle is
complete. Both original findings are fixed. Stage 1 acceptance remains
**blocked** by two regressions in the budget fix.

- C3 with `max_response_bytes: 1800` reports `no_path`,
  `unresolved_example_omitted: true`, `budget_exhausted: true`, and
  `omitted_by_budget.unresolved_example: 1`. A missing 4,096-byte name at a
  128-byte budget sets `locator.truncated` and `budget_exhausted`. The
  structured result was 572 bytes including metadata and hints.
- With source evidence enabled on a synthetic fixture, `semidx_impact`
  omits `source_text` for a found path, a negative witness, an unavailable
  unit, and a missing locator, including in the text fallback.
  `semidx_find_definitions` still returns recorded text on the same server.

New confirmed findings:

1. **P2, open.** Truncating the echoed locator suppresses incoming facts
   when they fit. In `probe.ts`, define a TypeScript function whose name is
   300 ASCII characters and call it once from another function. A target-only
   `semidx_impact` with `max_response_bytes: 32000` resolves the function
   and reports one incoming call, yet returns an empty `incoming_facts`
   array and counts one omitted fact in a response under 2,000 bytes. The
   pre-fix build and `semidx_references` return the call. A 240-character
   control also returns it. The locator cap sets the same flag that stops
   list rendering ([locator echo](../../src/mcp/tools.zig#L3146),
   [item admission](../../src/mcp/tools.zig#L527)). Record locator truncation
   without stopping admission of later items that fit.
2. **P2, open.** The proof retry hint can provide a budget too small for its
   own proof. On frozen C1, query `rebuild` to `levels` with
   `max_response_bytes: 128`. The pre-fix build suggests 2,353 bytes and
   the proof fits on that retry. The fix suggests 2,312 bytes and the retry
   returns `response_limit_reached` again. It then suggests 2,353 bytes
   and the whole two-hop proof fits. The reported minimum uses the size of
   the budget-dependent locator echo, which grows on retry
   ([budget calculation](../../src/mcp/tools.zig#L3373),
   [retry hint](../../src/mcp/tools.zig#L3466)). Compute the retry budget
   against a stable prefix and test that one retry with the advertised
   value can return the whole proof.

Independent verification used Zig `0.17.1`. Formatting, `zig build test-mcp
--summary all` (20/20 steps), `zig build test --summary all` (31/31 steps),
and `zig build --summary failures` passed. Some build steps used cached
results. A fresh `git archive 7bbe3b7` replay reproduced all four
default-budget outcomes, the same whole C1 proof as the legacy call, one
preflight scan per request, and the structured byte counts recorded above.
Both new findings were compared with the cached executable used for the
initial review. The preview gate was run during the initial review.

| Implementation criterion | Score | Evidence |
| --- | --- | --- |
| Semantic correctness | 1 | The four frozen outcomes agree, with two remaining response-contract defects. |
| Supported coverage | 1 | Ordinary fixtures pass, while a valid long locator loses a known incoming fact. |
| Incremental equivalence | 2 | Initial Stage 1 edit and fresh-index evidence still applies to the unchanged graph and preflight code. |
| Failure handling | 1 | The original omission is reported, while the advertised retry budget can still be too small. |

| Fix criterion | Budget | Source text |
| --- | --- | --- |
| Root cause | 2, original omission and echo are accounted for | 2, source text disabled before rendering |
| Before and after | 2, both original budget reproductions report exhaustion | 2, the same fixture emits impact source text only before the fix |
| Neighboring counterexample | 0, valid long locators and small proof budgets regress | 2, negative and unavailable results remain metadata-only |
| Positive control | 2, the four default-budget cases remain intact | 2, definition lookup preserves the explicit opt-in |

### Stage 1 Review Fix Cycle 2

Status: **fixed, awaiting independent re-review** (2026-12-26).

1. **Regression 1 (P2, fixed).** In `src/mcp/tools.zig`, `writeLocatorEcho`
   no longer sets `ctx.budget_exhausted = true` before list emission. Instead
   it returns `LocatorEchoResult { truncated, growth_to_full_echo }`, and
   `impactChecked` applies `if (locator_truncated) ctx.budget_exhausted = true;`
   only when writing the closing budget outcome (and on the early-return
   unresolved-target branch). As a result, a valid 300-char locator still
   reports `locator.truncated: true` and `budget_exhausted: true` without
   suppressing `incoming_facts` that fit in the remaining response budget.
2. **Regression 2 (P2, fixed).** `writeLocatorEcho` computes
   `growth_to_full_echo` as the exact byte delta between the shrunk echo and
   the stable `max_locator_echo_bytes`-capped echo (including the leading `,`
   field separator). `impactChecked` adds `locator_echo_growth` to
   `required_path_bytes` on `response_limit_reached`, so retrying once with
   `next_step.max_response_bytes` fits both un-truncated locator echoes and the
   whole proof.

Added two MCP stdio regression tests in `tests/mcp_call_path_test.zig`:

- `semidx_impact over stdio keeps incoming facts when a valid long locator echo is truncated` (300-char target + 240-char control)
- `semidx_impact over stdio retry with next_step.max_response_bytes fits the whole proof in one retry`

Before/after comparison (clean `git archive 7bbe3b7` and stdio fixtures):

| Case | Before (`b3e6f23`) | After fix |
| --- | --- | --- |
| 300-char valid TS function (`max_response_bytes: 32000`) | `incoming_calls_total: 1`, `incoming_facts: []` | `resolved`, `locator.truncated: true`, `budget_exhausted: true`, `incoming_calls_total: 1`, `incoming_facts.len: 1`, `omitted_by_budget.incoming_facts: 0` |
| 240-char control (`max_response_bytes: 32000`) | `incoming_facts.len: 1` | `resolved`, `locator.truncated` absent, `budget_exhausted: false`, `incoming_calls_total: 1`, `incoming_facts.len: 1` |
| `C1` (`rebuild` → `levels`, `max_response_bytes: 128` → single retry) | Suggested `2312`; retry returned `response_limit_reached` again | Suggests `2353`; single retry at `2353` returns `found` with whole `2`-hop proof (`target_locator_truncated: false`, `from_locator_truncated: false`) |
| `C3` (`rebuild` → `positions`, `max_response_bytes: 1800`) | `no_path`, `unresolved_example_omitted: true`, `budget_exhausted: true` | Preserved (`no_path`, `unresolved_example_omitted: true`, `budget_exhausted: true`, `omitted_by_budget.unresolved_example: 1`) |
| Missing 4,096-byte target name (`max_response_bytes: 128`) | `not_found`, `locator.truncated: true`, `budget_exhausted: true` | Preserved (`574 B`, `locator.truncated: true`, `budget_exhausted: true`) |
| `--allow-evidence-text` (`C1` and `semidx_find_definitions`) | `semidx_find_definitions`: `true`; `semidx_impact`: `false` | Preserved (`semidx_find_definitions`: `true`; `semidx_impact`: `false`) |

Verification commands and outcomes:

| Command | Outcome |
| --- | --- |
| `./scripts/check-zig-version.sh` | Passed (`Zig version 0.17.1 matches semidx target`) |
| `zig fmt --check build.zig build.zig.zon src tests` | Passed |
| `zig build --summary all` | Passed (`22/22 steps succeeded`) |
| `zig build test-mcp --summary all` | Passed (`20/20 steps succeeded; 144/145 tests passed (1 skipped)`) |
| `zig build test --summary all` | Passed (`31/31 steps succeeded; 15/15 tests passed`) |

#### Independent Re-review And Stage 1 Acceptance

Accepted revision `7d9fcf9` for Stage 1 after two completed fix cycles.
The same stdio reproductions confirmed both regressions on `b3e6f23` and
the corrections on `7d9fcf9`.

- A valid 300-character TypeScript name still sets `locator.truncated: true`
  and returns its fitting incoming fact, with
  `omitted_by_budget.incoming_facts: 0`. The 240-character control returns
  the same number of facts with a complete locator.
- Frozen C1 at 128 bytes previously advertised 2,312 bytes and needed
  another retry. The fix advertises 2,353 bytes and returns the full
  two-hop proof on the first retry. A neighboring fixture with a
  quoted file name and a multibyte identifier also returned the whole proof
  after one retry at the advertised budget.
- The `7bbe3b7` archive replay reproduced all four graph outcomes, their
  recorded structured byte counts, and one preflight scan per impact request.
  C1 matches the whole legacy proof. C3 at 1,800 bytes still reports the
  omitted witness. A missing 4,096-byte name still reports truncation and
  exhaustion, with a 572-byte structured result in the independent fixture.
  A source edit caused a stale refusal, followed by the changed result after
  sync and recovery of the original result after restore.
- With `--allow-evidence-text`, the found, negative, unavailable, and
  missing impact responses contain no `source_text` in either representation.
  `semidx_find_definitions` still returns source evidence as the positive
  control.

Independent verification with Zig `0.17.1` passed formatting,
`zig build test-mcp --summary all` (20/20 steps),
`zig build test --summary all` (31/31 steps), and
`zig build --summary failures`. Some steps reused Zig's cache. The
preview gate passed in the initial Stage 1 review and remains a final
candidate check under Plan 043.

| Criterion | Score | Evidence |
| --- | --- | --- |
| Semantic correctness | 2 | Whole proof parity, scoped negatives, and metadata-only impact responses. |
| Supported coverage | 2 | Four frozen cases, a 300-character locator, and the 240-character control. |
| Incremental equivalence | 2 | Stale refusal, synchronized edit and restore, and the Stage 1 fresh-index comparison. |
| Failure handling | 2 | Tagged omissions, bounded locator echo, and a successful first proof retry. |
| Fix root cause | 2 | Locator truncation is applied after list selection, and retry sizing includes escaped locator growth. |
| Fix before and after | 2 | Both prior failures reproduced on the earlier executable and cleared on the reviewed revision. |
| Fix neighboring counterexample | 2 | The quoted path and multibyte identifier fit on retry, and the shorter locator stays complete. |
| Fix positive control | 2 | Default-budget replay and the definition lookup source-text opt-in retain their original behavior. |

Plan 043 remains in progress. On 2026-12-26 the operator accepted
[ADR 034](../adr/034_typescript_same_class_private_this_calls.md) in recorded
message #49721, satisfying the decision prerequisite for Stage 2.

## Stage 2: Resolve A Narrow TypeScript Receiver Case

Status: **implemented, awaiting independent review** (2026-12-26).

### Implementation Summary

- Updated `src/frontends/typescript.zig` (`version = plan-043+ts-abi15`) to
  implement [ADR 034](../adr/034_typescript_same_class_private_this_calls.md)
  Rule 5:
  - Emits `typescript.accessibility = private | protected | public` on covered
    methods when an explicit `accessibility_modifier` is present.
  - Adds `collectPropertyMutations` (explicit stack, skipping type-only
    subtrees) to record member writes/updates/`delete`, string-literal
    subscript writes, dynamic `this[k]` / `.prototype[k]` writes, and
    `Object.assign` / `Object.defineProperty` / `Object.defineProperties` /
    `Reflect.set` / `Reflect.defineProperty` / `Reflect.deleteProperty` calls
    targeting `this` or `.prototype`.
  - Adds `ClassThisInfo` tracking class eligibility (`abstract`, decorated,
    duplicate or reassigned class binding, `extends`, `static {}` block,
    computed member names) and every class member (ordinary methods, fields,
    `constructor` parameter properties, accessors, `abstract_method_signature`,
    and `method_signature` overloads), handling `tree-sitter-typescript`'s
    sibling `decorator` nodes inside `class_body`.
  - Tracks lexical `this` scope in `CallScope` / `walkCallsInSubtree`
    (preserving nested `arrow_function`s without explicit `this` parameters;
    clearing `this` inside nested `function_expression`, `function_declaration`,
    `generator_function`, `generator_function_declaration`, object-literal
    `method_definition`, and arrows with an explicit `this` parameter).
  - Resolves plain non-optional `this.name(...)` (unparenthesized or
    parenthesized `this`) to the enclosing class's unique ordinary `private`
    instance method as `CALLS / fact` with method `"same-class private instance
    method call through lexical this"`, and keeps `super.name(...)` and every
    failing `this.name(...)` case `unresolved` with a specific explanation.
- Updated `capabilities.coverage_note` in `src/frontends/typescript.zig`,
  `docs/spec/capability_matrix.md#typescript`, `SPEC.md#implemented-slices`,
  `MEMORY.md`, and `CHANGELOG.md`.
- Updated the TypeScript MCP discovery test in `src/mcp/root.zig` (`plan-043+`,
  `ADR 034` note, incoming provenance, `semidx_call_path` & `semidx_impact`
  1-hop `found`, and unresolved constructor parameter property control).
- Added positive, negative-control (`vis.ts`, `cls.ts`, `scope.ts`,
  `mut_*.ts`, `reload.ts`), and incremental edit-history parity tests
  (`visibility`, `mutation`, `extends`, `remove`, `restore` against a fresh
  index) in `tests/vertical_slice_test.zig`.

### Verification Lanes

| Command | Outcome |
| --- | --- |
| `./scripts/check-zig-version.sh` | Passed (`Zig version 0.17.1 matches semidx target`) |
| `zig fmt --check build.zig build.zig.zon src tests` | Passed |
| `zig build test-core -Dgrammars-dir=/nonexistent -Dtree-sitter-prefix=/nonexistent --summary all` | Passed (`9/9 steps succeeded; 7/7 tests passed`) |
| `zig build test-mcp --summary all` | Passed (`20/20 steps succeeded; 144/145 tests passed (1 skipped)`) |
| `zig build test --summary all` | Passed (`31/31 steps succeeded; 191/191 tests passed`, including `176/176` vertical slice tests) |
| `zig build --summary all` | Passed (`22/22 steps succeeded`) |
| `zig build preview-gate --summary all` | Passed (`22/22 steps succeeded; 7/7 tests passed`; `dogfood` recovery over `154` units: `32` one-shot / `28` rebuilds, `32` sticky / `29` rebuilds) |

### Three-Way `AISymphony` `7bbe3b7` Replay (`clean_archive_7bbe3b7`)

Replayed against a fresh `git archive 7bbe3b7` extraction
(`source_state_id`:
`af2521b3df23fa37d891d35247027dae6f2c6b104285de59476cc88220889073`, `147`
current units: `89` Elixir, `58` TypeScript; `0` `analysis_failed`, `218`
`unsupported_construct`, `20` `confirmed_absence`). Initial `semidx_sync` on
the debug binary took `2,813.5 ms`. `semidx_health` `detail: "full"` reports
`frontend.typescript` `plan-043+ts-abi15` with `ADR 034` in `coverage_note`,
and `Backend.start` carries `typescript.accessibility: "private"`.

| Case | `0.2.0` baseline | Stage 1 (`semidx_impact`) | Stage 2 (`semidx_impact` + ADR 034) |
| --- | --- | --- | --- |
| `C1` (`rebuild` → `levels`) | `found` (`2` hops, `59` inspected), `3`/`3` (`3,849 B`) or `4`/`4` (`5,324 B`) | `found` (`2` hops, `59` inspected), `1`/`1` (`3,222 B`) | `found` (`2` hops, `59` inspected), `1`/`1` (`3,222 B`), `8.4 ms` |
| `C2` (`Backend.request` → `Backend.start`) | `no_path` (`10` inspected, `0` facts, `1` mention), `4`/`4` (`4,987 B`) | `no_path` (`10` inspected, `unresolved_example` `start` line `86`, `matched: true`), `1`/`1` (`2,787 B`) | **`found` (`1` hop `CALLS / fact` at `vscode/src/extension.ts:86`, `2` inspected, `1` incoming `CALLS / fact`, `0` mentions), `1`/`1` (`2,441 B`), `8.2 ms`** |
| `C3` (`rebuild` → `positions`) | `no_path` (`145` inspected, `0` facts), `4`/`4` (`4,546 B`) | `no_path` (`145` inspected, `has` line `194`), `1`/`1` (`2,385 B`) | `no_path` (`145` inspected, `has` line `194`), `1`/`1` (`2,385 B`), `8.3 ms` |
| `C4` (`notify` → `registerBacklog`) | `no_path` (`2` inspected, `0` false facts), `4`/`4` (`5,090 B`) | `no_path` (`2` inspected), `1`/`1` (`2,974 B`) | `no_path` (`2` inspected, `0` false facts), `1`/`1` (`2,974 B`), `8.1 ms` |

- Legacy `semidx_call_path` parity on `C2`: `found`, `1` hop, `2` inspected,
  `CALLS / fact` `current` from `frontend.typescript` at
  `vscode/src/extension.ts:86`.
- Neighboring control in `Backend.start`: `this.backlogChanged()` at
  `vscode/src/extension.ts:46` remains `unresolved` (`"the target member on
  the enclosing class is a field or constructor parameter property, not a
  private instance method"`).
- Control in `layoutPoints`: both `place(...)` calls (`lines 159, 161`) remain
  `unresolved` (`"the callee name is bound by a parameter or local declaration
  in the enclosing callable"`).
- Zero new false facts on `C1`, `C3`, `C4`, or `this.backlogChanged()`.

Positive `C2` `call_path` slice (Stage 2):

```json
{"from_entity_id":1296,"to_entity_id":1295,"max_hops":null,"candidate_budget":100000,"inspected_candidates":2,"outcome":"found","path":{"hops":1,"definitions":[{"id":1296,"name":"request","path":"vscode/src/extension.ts","range":{"start_line":85,"end_line":96}},{"id":1295,"name":"start","path":"vscode/src/extension.ts","range":{"start_line":27,"end_line":83}}],"steps":[{"assertion_id":9744,"source_id":1296,"target_id":1295,"kind":"calls","resolution":{"category":"fact"},"freshness":"current","producer":{"name":"frontend.typescript"},"call_site":{"path":"vscode/src/extension.ts","range":{"start_line":86,"end_line":86}}}]}}
```

Negative `C3` `call_path` slice (Stage 2):

```json
{"from_entity_id":1280,"to_entity_id":1262,"max_hops":null,"candidate_budget":100000,"inspected_candidates":145,"outcome":"no_path","unresolved_example":{"prefix":{"hops":0,"definitions":[{"id":1280,"name":"rebuild","path":"vscode/src/backlogGraphView.ts","range":{"start_line":191,"end_line":246}}],"steps":[]},"call":{"assertion_id":9477,"source_id":1280,"designator":{"name":"has"},"kind":"calls","resolution":{"category":"unresolved","missing":"target_entity","explanation":"member and receiver calls are not resolved unless qualified by an established relative namespace import"},"freshness":"current","producer":{"name":"frontend.typescript"},"call_site":{"path":"vscode/src/backlogGraphView.ts","range":{"start_line":194,"end_line":194}}}},"unresolved_example_matched_target_name":false}
```

### Stale And Edit/Sync/Restore Evidence (`vscode/src/extension.ts`)

On the temporary `clean_archive_7bbe3b7` copy:

1. Edited `private start()` to `public start()` and called `semidx_impact`
   before `semidx_sync`: refused with `isError: true`, prefix
   `semidx_preflight_out_of_date`.
2. After `semidx_sync` (`source_state_id` changed): `C2` downgraded to
   `no_path`, `incoming_calls_total: 0`, unresolved explanation `"the target
   method on the enclosing class is not declared \`private\`"`.
3. Restored `private start()` and ran `semidx_sync`: `source_state_id` matched
   the original archive identity and `C2` returned `found`, `1` hop.

### Remaining Gaps And Follow-Up Recommendation

- With `C1` and `C2` now fully proven in one `semidx_impact` call (`0` reads
  needed for reachability), the remaining hand reads on the frozen corpus are:
  - `C4` (`backlogChanged` Elixir stdout JSON event -> TypeScript handler):
    `2` hand reads across languages. If cross-language protocol links matter
    next, propose a separate [Idea 015](../ideas/015_cross_language_edges.md)
    pilot with explicit evidence for sender, transport, and receiver.
  - `C3` (`layoutPoints(place: typeof positions)` reloadable callback): `1`
    hand read for dynamic callback flow. Track under
    [Follow-up 029](../followups/029_potential_impact_through_dynamic_dispatch.md).
- Broad adoption prioritization stays with
  [Plan 017](017_adoption_baseline_and_priority_selection.md).

### Open Questions For Independent Review

1. **Property mutation scope:** `collectPropertyMutations` checks `.name` and
   `["name"]` writes across the entire unit regardless of receiver type. This
   is sound and prevents false positives when a method is aliased, though an
   unrelated object's `x.start = ...` in the same file would withhold Rule 5 on
   `C.private start()`. Confirm whether unit-wide conservativeness is preferred
   over narrower receiver checks.
2. **Dynamic `this` mutation coverage (resolved in Stage 2 hardening):**
   `isDynamicObjectMutationCall` now unwraps optional chaining and covers
   `Object?.assign`, `Object.assign?.`, `Reflect?.set`, and sibling
   `Object.defineProperty` / `Object.defineProperties` /
   `Reflect.defineProperty` / `Reflect.deleteProperty` forms. Arbitrary wrapper
   helpers (`mutate(this)`) remain outside static Rule 5 scope and are
   documented in ADR 034 and `docs/spec/capability_matrix.md`.
3. **Direct local `this` alias (resolved in Stage 2 hardening):**
   `collectDirectThisAliases` tracks direct same-method aliases
   (`const self = this`, `self = this`) inside the method's lexical `this`
   scope and feeds them into both dynamic `Object`/`Reflect` mutation checks
   and subscript writes (`self[k] = ...`). Multi-hop alias chains
   (`const a = this; const b = a`) remain outside static Rule 5 scope and are
   documented in ADR 034 and `docs/spec/capability_matrix.md`.
4. **Live `AISymphony` working copy drift:** During Stage 1 and Stage 2 the
   live `AISymphony` checkout moved from `7bbe3b7` to `0056991`; all replays
   used a clean `git archive 7bbe3b7` extraction for exact reproducibility.
   Confirm no additional replay on `0056991` is required before closing Plan
   043.
5. **Follow-up sequencing:** After independent review accepts Stage 2, decide
   whether to close Plan 043 and open a separate Idea 015 pilot for
   `backlogChanged`, or return to Plan 017.

### Stage 2 Hardening Before Final Acceptance

Status: **implemented, awaiting independent re-review** (2026-12-26).

1. **Optional-chained `Object`/`Reflect` mutation calls.**
   `isDynamicObjectMutationCall` in `src/frontends/typescript.zig` now unwraps
   `fn_node` with `unwrapMutationTarget` and no longer bails on
   `isOptionalChained(fn_node)`, catching `Object?.assign(this, ...)`,
   `Object.assign?.(this, ...)`, `Reflect?.set(this, ...)`, and sibling
   `Object.defineProperty` / `Object.defineProperties` /
   `Reflect.defineProperty` / `Reflect.deleteProperty` forms.
2. **Direct same-method `this` aliases (`const self = this`).**
   `collectDirectThisAliases` records direct assignments/initializers from
   `this` within each `method_definition`'s lexical `this` scope (isolated per
   method; never descending into nested functions, generators, classes, or
   nested object-literal methods). `scanSubtreeMutations` threads those aliases
   into both `isDynamicObjectMutationCall` and `recordMutatedTarget` (`self[k]
   = ...`). Multi-hop alias chains (`const a = this; const b = a`) and
   arbitrary wrapper helpers (`mutate(this)`) are documented as outside static
   Rule 5 scope in
   [ADR 034](../adr/034_typescript_same_class_private_this_calls.md) and
   `docs/spec/capability_matrix.md#typescript`.

Added regressions and controls in `tests/vertical_slice_test.zig`:

- Negatives (`unresolved`, `"dynamic mutation"`): `Object?.assign(this, o)`,
  `Object.assign?.(this, o)`, `Reflect?.set(this, k, 1)`,
  `const self = this; Object.assign(self, o);`,
  `const self = this; Object?.assign(self, o);`, and
  `const self = this; self[k] = () => 2;`.
- Positive controls (`CALLS / fact` to `start`): `mutateOther`
  (`Object.assign(other, o)`), `unusedSelf` (`const self = this; return
  this.start();`), and sibling-method isolation (`siblingSelf` with
  `const self = {}; Object.assign(self, o);`).
- Edit-history parity cycles (`expectTypeScriptMatchesFresh` after every step):
  add `Object?.assign(this, {})` → `unresolved` → remove → `fact`;
  add `const self = this; Object.assign(self, {});` → `unresolved` → remove →
  `fact`.

`clean_archive_7bbe3b7` replay confirmed all four frozen cases unchanged:
`C1` (`found`, `2` hops, `59` inspected, `3,222 B`),
`C2` (`found`, `1` hop `CALLS / fact` at `vscode/src/extension.ts:86`, `2`
inspected, `2,441 B`, matching legacy `semidx_call_path`),
`C3` (`no_path`, `145` inspected, `2,385 B`, `place(...)` unresolved),
`C4` (`no_path`, `2` inspected, `2,974 B`, `0` false facts), and
`this.backlogChanged()` (`line 46`) remaining `unresolved`.

Verification lanes:

| Command | Outcome |
| --- | --- |
| `./scripts/check-zig-version.sh` | Passed (`Zig version 0.17.1 matches semidx target`) |
| `zig fmt --check build.zig build.zig.zon src tests` | Passed |
| `zig build test-core -Dgrammars-dir=/nonexistent -Dtree-sitter-prefix=/nonexistent --summary all` | Passed (`9/9 steps succeeded; 7/7 tests passed`) |
| `zig build test-mcp --summary all` | Passed (`20/20 steps succeeded; 144/145 tests passed (1 skipped)`) |
| `zig build test --summary all` | Passed (`31/31 steps succeeded; 327/327 tests passed`) |
| `zig build --summary all` | Passed (`22/22 steps succeeded`) |
| `zig build preview-gate --summary all` | Passed (`22/22 steps succeeded; 7/7 tests passed`; `dogfood` recovery over `154` units: `32` one-shot / `28` rebuilds, `32` sticky / `29` rebuilds) |

### Stage 2 Follow-Up Fixes (Escaped Identifiers, Parenthesized Object, Scoped Alias Shadowing)

Status: **implemented, awaiting independent re-review** (2026-12-26). Base: `641e70d`. Commit: `61928f4`.

1. **ECMAScript identifier escapes (`const self = this; Object.assign(s\u0065lf, ...)`).**
   Added `decodeJsIdentifier(arena, raw)` in `src/frontends/typescript.zig`
   (zero-allocation fast path when no backslash is present; decodes `\uXXXX`
   and `\u{...}` code points, rejecting surrogates and values above `0x10FFFF`).
   Decoded names are used for `this`-alias declarations and lookups,
   `Object`/`Reflect` receiver and method names, `prototype`, and
   `mutated_properties` insertions/checks.
2. **Parenthesized `Object`/`Reflect` receiver (`(Object)?.assign(this, ...)`).**
   `isDynamicObjectMutationCall` now unwraps `fn_node.childByFieldName("object")`
   with `unwrapMutationTarget` in addition to `raw_fn`, catching
   `(Object)?.assign(this, ...)`, `((Object)).assign(this, ...)`, and
   equivalent `Reflect` forms while preserving existing `Object.assign`,
   `Object.assign?.`, and `Object?.assign` behavior.
3. **Lexical scope tracking for `this` aliases.**
   Replaced the flat per-method alias map with an explicit-stack forward
   walker (`MutWalkFrame`, `AliasBinding`, `lookupIsThisAlias`) tracking
   block scopes, `for`/`for-in`/`catch` scopes, `var` hoisting, `method_definition`
   resets, `arrow_function` captures/parameters (parenthesized, single
   unparenthesized, and escaped), and nested `function`/generator/`class`
   boundaries. Shadowing `const self = {}` inside a nested block or taking a
   `self` parameter in an arrow function no longer suppresses `CALLS / fact` on
   `this.start()`, while an arrow capturing an outer `this` alias still blocks it.

Added regressions and controls in `tests/vertical_slice_test.zig`:

- Negatives (`unresolved`, `"dynamic mutation"`): `mut_self_esc_arg.ts`
  (`Object.assign(s\u0065lf, ...)`), `mut_self_esc_decl.ts`
  (`const s\u0065lf = this; Object.assign(self, ...)`), `mut_paren_obj_opt.ts`
  (`(Object)?.assign(this, ...)`), `mut_paren_obj_dbl.ts`
  (`((Object)).assign(this, ...)`), and `mut_self_arrow_cap.ts` (arrow
  capturing outer `self`).
- Positive controls (`CALLS / fact` to `start`): `shadowedBlock`,
  `shadowedArrowParam` (including escaped `(s\u0065lf: object)`), and
  `shadowedSingleArrow` (`self => ...`), alongside preserved `mutateOther`,
  `unusedSelf`, and `siblingSelf`.
- Edit-history parity cycles (`expectTypeScriptMatchesFresh` after every step):
  add/remove `const self = this; Object.assign(s\u0065lf, { start: () => 2 })`
  (`unresolved` → `fact`), add/remove `(Object)?.assign(this, { start: () => 2 })`
  (`unresolved` → `fact`), and inner-block `const self = {}` shadowing (stays
  `fact`).

`clean_archive_7bbe3b7` replay confirmed all four frozen cases unchanged:
`C1` (`found`, `2` hops, `59` inspected, `3,222 B`),
`C2` (`found`, `1` hop `CALLS / fact` at `vscode/src/extension.ts:86`, `2`
inspected, `2,441 B`, matching legacy `semidx_call_path`),
`C3` (`no_path`, `145` inspected, `2,385 B`, `place(...)` unresolved),
`C4` (`no_path`, `2` inspected, `2,974 B`, `0` false facts), and
`this.backlogChanged()` (`line 46`) remaining `unresolved`.

Verification lanes:

| Command | Outcome |
| --- | --- |
| `./scripts/check-zig-version.sh` | Passed (`Zig version 0.17.1 matches semidx target`) |
| `zig fmt --check build.zig build.zig.zon src tests` | Passed |
| `zig build test-core -Dgrammars-dir=/nonexistent -Dtree-sitter-prefix=/nonexistent --summary all` | Passed (`9/9 steps succeeded; 7/7 tests passed`) |
| `zig build test-mcp --summary all` | Passed (`20/20 steps succeeded; 144/145 tests passed (1 skipped)`) |
| `zig build test --summary all` | Passed (`31/31 steps succeeded; 327/327 tests passed`) |
| `zig build --summary all` | Passed (`22/22 steps succeeded`) |
| `zig build preview-gate --summary all` | Passed (`22/22 steps succeeded; 7/7 tests passed`; `dogfood` recovery over `154` units: `32` one-shot / `28` rebuilds, `32` sticky / `29` rebuilds) |

#### Independent Stage 2 Re-review

Decision **blocked** on `61928f4` (review fix cycle 2, 2026-12-26).
The three findings from review of `641e70d` are fixed. Both newly observed
regressions reproduced on `61928f4` and passed on a build from `641e70d`.

1. **P1, open. Assignment to an outer binding is lost at block exit.**
   Use this body in `C.request()`, with `private start() { return 1; }`.

   ```ts
   let self: C;
   { self = this; }
   Object.assign(self, { start: () => 2 });
   return this.start();
   ```

   TypeScript 5.9.3 accepts it under `--strict --noEmit` and Bun returns `2`.
   The same result holds with `const k = 'start'; self[k] = () => 2` in place
   of `Object.assign`. In both cases `semidx_impact` for `request` to `start`
   changed from `no_path` with an unresolved mutation to `found` with one
   current `frontend.typescript` `calls / fact` at the final invocation.
   The walker appends a block-local alias entry for the assignment and drops
   it at block exit even though the existing binding belongs to the enclosing
   scope. Track the assignment on the resolved binding and keep the shadowing
   controls. [Assignment](../../src/frontends/typescript.zig#L3144),
   [block exit](../../src/frontends/typescript.zig#L3029).
2. **P1, open. A direct alias declared in a `switch` case is missed.**
   In the same method, execute
   `switch (1 as number) { case 1: const self = this; Object.assign(self, { start: () => 2 }); break; }`
   before `return this.start()`. Strict type checking succeeds and Bun returns
   `2`. The MCP result changed from mutation `unresolved` to the same false
   `calls / fact`. The walker enters `switch_body` but never registers lexical
   declarations under the cases. Register them within the switch's shared
   lexical scope and cover the case with a negative fixture.
   [Scope entry](../../src/frontends/typescript.zig#L3114).

Independent stdio checks on 18 strict TypeScript fixtures confirmed `unresolved`
for escaped alias references and declarations, brace-form escapes, and
parenthesized `Object`/`Reflect`. The ordinary call and both block and arrow
shadowing controls retained their facts. The prior `Object?.assign` and direct
alias reproductions remained fixed. Six edit/sync/restore cycles agreed with a
fresh index, including reproduction of the outer-binding error on both indices.
MCP refused reads after an edit and before sync. Restoring the original bytes
recovered the original source-state identity and fact.

Replay of `git archive 7bbe3b7` reproduced C1 `found` (two hops), C2 `found`
(one current fact at `vscode/src/extension.ts:86`, identical to the legacy
`semidx_call_path` proof), and C3/C4 `no_path`. Outgoing references kept
`backlogChanged()` and the two `place()` calls unresolved. With Zig `0.17.1`,
the build and formatting check passed. The independent reruns of `test-core`,
`test-mcp`, and `test` passed 9/9, 20/20, and 31/31 build steps respectively,
with cached steps. The recorded final-candidate `preview-gate` log passed
22/22 steps and its one-shot and sticky allocation recovery checks.

| Implementation criterion | Score | Evidence |
| --- | --- | --- |
| Semantic correctness | 1 | The original three issues are resolved. Block assignment and `switch` now emit a false fact. |
| Supported coverage | 1 | C1–C4 and ordinary calls hold. Two same-method alias forms supported by the base revision regress. |
| Incremental equivalence | 2 | Six edit histories matched fresh indices and restored the original source-state identity. |
| Failure handling | 2 | Pre-sync requests failed closed. The final-candidate preview gate passed allocation failure recovery. |

| Fix criterion | Score | Evidence |
| --- | --- | --- |
| Root cause | 2 | Decode identifier escapes, unwrap the mutation API receiver, and distinguish block and parameter bindings. |
| Before and after | 2 | The three reported reproductions behave as required on `61928f4`, with `641e70d` as the comparison. |
| Neighboring counterexample | 0 | The outer-binding and `switch` fixtures emit facts after mutating the private method. |
| Positive control | 2 | Ordinary calls and independently bound block and arrow variables retain the current fact. |

### Stage 2 Follow-Up Fixes (Cycle 3: Outer-Binding Assignment and Switch Case Scope)

Implemented in `533ccb4` on `bb24962` and independently accepted below
(2026-12-26).

Replaced the single-pass `AliasBinding` / `hoisted_var` walker in
`src/frontends/typescript.zig` with a two-pass lexical `BindingKey` walker
(`{ scope_start, scope_end, name }`, `AliasSet`, `walkPropertyMutations`):

1. **Pass 1 (`collect_aliases`):** Registers module top-level lexical and
   `export_statement` bindings, hoists function/method/arrow/program `var`
   declarations via `preScanHoistedVars` (including unbraced `if (...) var`
   and `for (var ... in/of ...)` without crossing nested function/class/static
   boundaries), registers `switch_body` declarations inside `switch_case` and
   `switch_default` within the switch's shared lexical scope, registers
   non-static `public_field_definition` `this` scopes, and records direct
   `this` aliases on the resolved `BindingKey` from `variable_declarator`,
   `assignment_expression`, logical `augmented_assignment_expression` (`||=`,
   `??=`, `&&=`), and eligible default parameters (`self = this`).
2. **Pass 2 (`collect_mutations`):** Walks the same scope structure and
   resolves identifier targets against `this_aliases` using the innermost
   matching `BindingKey`. Reassigning an outer `let self` inside a nested
   block keeps `self` marked as a `this` alias after block exit (covering both
   `Object.assign(self, ...)` and dynamic `self[k] = ...`), `const self = this`
   inside `switch` `case`/`default` clauses is tracked in the shared switch
   scope, and forward-captured arrows see later assignments to the same outer
   binding, while inner block/switch/arrow shadowing still preserves
   `CALLS / fact`.

Added regressions and controls in `tests/vertical_slice_test.zig`:

- Negatives (`unresolved`, `"dynamic mutation"`): `mut_self_block_assign.ts`
  (`let self: M21; { self = this; } Object.assign(self, ...)`),
  `mut_self_block_sub.ts` (`(self as any)[k] = () => 2`),
  `mut_self_switch_case.ts` (`switch` `case 1: const self = this`),
  `mut_self_switch_default.ts` (`switch` `default: const self = this`),
  `mut_self_if_var.ts` (`if (true) var self: any = this`), and
  `mut_self_arrow_fwd.ts` (arrow capturing `let self` assigned later).
- Positive controls (`CALLS / fact` to `start`): `shadowedSwitchCase`
  (`switch` `case` declaring inner `const self = {}`) and
  `shadowedBlockReassign` (outer `const self = {}`, inner `let self = {}; self = this;`).
- Edit-history parity cycles (`expectTypeScriptMatchesFresh` after every step):
  add/remove `mutated_block_assign` (`unresolved` → `fact`), add/remove
  `mutated_switch_case` (`unresolved` → `fact`), and `shadowed_switch_ok`
  (stays `fact`).

`clean_archive_7bbe3b7` replay confirmed all four frozen cases unchanged:
`C1` (`found`, `2` hops, `59` inspected, `3,222 B`, `9.1 ms`),
`C2` (`found`, `1` hop `CALLS / fact` at `vscode/src/extension.ts:86`, `2`
inspected, `2,441 B`, `8.5 ms`, matching legacy `semidx_call_path`),
`C3` (`no_path`, `145` inspected, `2,385 B`, `8.3 ms`, `place(...)` lines
`159, 161` unresolved),
`C4` (`no_path`, `2` inspected, `2,974 B`, `8.3 ms`, `0` false facts), and
`this.backlogChanged()` (`line 46`) remaining `unresolved`. The stale
edit/sync/restore probe refused pre-sync reads (`semidx_preflight_out_of_date`),
downgraded `public start()` to `no_path`, and restored the original
`source_state_id` and `found` (`1` hop).

Verification lanes:

| Command | Outcome |
| --- | --- |
| `./scripts/check-zig-version.sh` | Passed (`Zig version 0.17.1 matches semidx target`) |
| `zig fmt --check build.zig build.zig.zon src tests` | Passed |
| `zig build test-core -Dgrammars-dir=/nonexistent -Dtree-sitter-prefix=/nonexistent --summary all` | Passed (`9/9 steps succeeded; 7/7 tests passed`) |
| `zig build test-mcp --summary all` | Passed (`20/20 steps succeeded; 144/145 tests passed (1 skipped)`) |
| `zig build test --summary all` | Passed (`31/31 steps succeeded; 327/327 tests passed`) |
| `zig build --summary all` | Passed (`22/22 steps succeeded`) |
| `zig build preview-gate --summary all` | Passed (`22/22 steps succeeded; 7/7 tests passed`; `dogfood` recovery over `154` units: `32` one-shot / `28` rebuilds, `32` sticky / `29` rebuilds) |

#### Independent Acceptance of Stage 2

**Accepted at `533ccb4` after three fix cycles** (2026-12-26). This decision
covers the bounded TypeScript rule under ADR 034. Plan 043's broader closure
and follow-up sequencing remain open.

- **Outer binding fixed.** An inner block's `self = this` is recorded against
  the outer `let self` binding. Both `Object.assign(self, ...)` and a dynamic
  `self[k]` write now yield an unresolved mutation with zero incoming facts
  and `no_path` from `request` to `start`. Both reproduced as false facts at
  `61928f4`.
- **Switch binding fixed.** A `const self = this` declared in a `case` or
  `default` is recognized within the shared switch scope. The `case`
  reproduction that emitted a false fact at `61928f4` now gives the same
  unresolved mutation and `no_path`.
- `tsc 5.9.3 --strict --noEmit --target ESNext --module ESNext` and Bun
  validated 24 independent fixtures. All produced the expected MCP result.
  Prior optional, escaped and parenthesized forms still suppress the fact
  when a mutation is observed. Ordinary calls and unrelated shadowed bindings
  still produce a current fact. The new positive controls covered a shadowed
  `switch` binding and reassignment of an inner block binding.
- Eight fixture edit/sync/restore cycles failed closed before sync, matched
  fresh indices after sync and recovered the starting source-state identity
  and fact on restore. This included both reproduced regressions and a
  `switch` shadowing control.
- On a clean `git archive 7bbe3b7` of AISymphony (147 units, source state
  `af2521b3df23fa37d891d35247027dae6f2c6b104285de59476cc88220889073`),
  C1 was `found` in two hops, C2 was `found` in one hop, and C3/C4 were
  `no_path`. C2 returned one current `frontend.typescript` `calls / fact`
  at `vscode/src/extension.ts:86`, equal to the legacy `semidx_call_path`
  proof in the same snapshot. `backlogChanged()` at line 46 and both
  `place()` sites at lines 159 and 161 remained unresolved.
- MCP discovery listed `semidx_impact`, and the C2 proof used one preflight
  scan and returned metadata only. On the archive, an edit changing `private`
  to `public` refused the query before sync and produced `no_path` after
  sync, matching a fresh index. Restoration returned the original source
  identity, method definitions and fact location. The restored assertion
  received a new ID after its removal.

| Independent command | Result |
| --- | --- |
| `./scripts/check-zig-version.sh` | Zig `0.17.1` matched the pin |
| `zig fmt --check build.zig build.zig.zon src tests` | Passed |
| `zig build --summary all` | 22/22 steps |
| `zig build test-core -Dgrammars-dir=/nonexistent -Dtree-sitter-prefix=/nonexistent --summary all` | 9/9 steps |
| `zig build test-mcp --summary all` | 20/20 steps |
| `zig build test --summary all` | 31/31 steps |
| `zig build preview-gate --summary all` | 22/22 steps, 7/7 tests. One-shot and sticky allocation recovery passed over 154 units and 32 fault points each |

The build and test lanes reused cached steps. The independent fixture replay,
archive replay and allocation recovery checks ran in new local processes.

| Implementation criterion | Score | Evidence |
| --- | --- | --- |
| Semantic correctness | 2 | Both regressions now produce unresolved mutation evidence. C2 retains the exact target and call site. |
| Supported coverage | 2 | All 24 fixture expectations and all four frozen cases passed, including current fact and unresolved controls. |
| Incremental equivalence | 2 | Eight fixture edit histories and the real C2 edit matched fresh analysis and restored previous semantics. |
| Failure handling | 2 | Stale requests failed closed, and the gate recovered from both allocation fault modes. |

| Fix criterion | Score | Evidence |
| --- | --- | --- |
| Root cause | 2 | Assignment marks the resolved binding key, and switch clauses register declarations in the containing switch scope. |
| Before and after | 2 | The outer assignment and switch cases that emitted false facts under `61928f4` return unresolved under `533ccb4`. |
| Neighboring counterexample | 2 | Dynamic indexed writes and `default` aliases are detected. Unrelated shadowed bindings preserve the fact. |
| Positive control | 2 | Ordinary private calls and the C2 replay keep one current fact with the expected location and producer. |

## Closure Summary

Status: **completed** (2026-12-26). Both implementation stages and ADR 034 are
accepted; Plan 043 and this log move to `completed` /
`historical_reference_only`.

### Accepted Stage Revisions

| Stage | Accepted revision | Review record |
| --- | --- | --- |
| Stage 0 (AISymphony `7bbe3b7` baseline, probes, ADR 034 draft) | `4c28e2f` | Baseline frozen in this log |
| Stage 1 (`semidx_impact`) | `7d9fcf9` (after 2 fix cycles) | `2c2cecb` |
| ADR 034 acceptance | `6f08ea0` | `docs/adr/README.md` synchronized |
| Stage 2 (same-class `private` `this.method(...)` calls) | `533ccb4` (after 3 fix cycles) | `f7d4879` |

### Measured Benefit On Frozen `AISymphony` `7bbe3b7`

- **Stage 1 (`semidx_impact`):** Reduced cold two-endpoint impact queries
  (including incoming facts and labelled unresolved candidate mentions) from
  `4` MCP calls / `4` preflight scans (`3` calls / `3` scans path-only) to `1`
  MCP call / `1` preflight scan with metadata-only output (`0` `source_text`,
  even under `--allow-evidence-text`).
- **Stage 2 ([ADR 034](../adr/034_typescript_same_class_private_this_calls.md)):**
  Recovered `C2` (`Backend.request` → `Backend.start` at
  `vscode/src/extension.ts:86`) as one current `CALLS / fact` matching legacy
  `semidx_call_path`, with `0` false facts across `this.backlogChanged()`,
  `C3` (`place(...)`), and `C4` (`backlogChanged`).

### Drift Control And Follow-Up Sequencing

- Relevant source-of-truth owners are aligned: `ARCHITECTURE_CONSTITUTION.md`
  remains untouched and sealed; [ADR 034](../adr/034_typescript_same_class_private_this_calls.md)
  is `accepted`; `docs/mcp/local_preview.md`, `docs/spec/capability_matrix.md`,
  `SPEC.md`, `CHANGELOG.md`, and `MEMORY.md` match the shipped behavior. The
  temporary operator priority exception for Plan 043 is closed.
- Broad adoption baseline and priority order return to
  [Plan 017](../plans/017_adoption_baseline_and_priority_selection.md) and the
  operator. Remaining frozen-corpus hand reads remain deferred to
  [Idea 015](../ideas/015_cross_language_edges.md) (`backlogChanged`
  cross-language boundary, `2` hand reads) and
  [Follow-up 029](../followups/029_potential_impact_through_dynamic_dispatch.md)
  (`place(...)` dynamic callback, `1` hand read).
