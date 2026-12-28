---
title: "Focused impact queries and TypeScript receiver calls"
doc_type: "plan"
lifecycle: "completed"
status: "completed"
agent_action: "historical_reference_only"
updated: "2026-12-26"
---

# 043 Focused Impact Queries And TypeScript Receiver Calls

## Outcome

Answer a bounded impact question in one MCP request over a current snapshot.
Recover one frequently missing call family in TypeScript. Qualify the query and
the frontend change separately so the result shows whether fewer calls or better
coverage improved the answer.

Keep the existing graph, reconciliation, and snapshot model. Follow the
[frozen constitution](../../ARCHITECTURE_CONSTITUTION.md) and preserve the
boundaries in [ADR 003](../adr/003_reject_name_match_assertions.md),
[ADR 014](../adr/014_distinguish_snapshot_analysis_from_working_copy_sync.md),
[ADR 027](../adr/027_explain_impact_with_bounded_call_paths.md), and
[ADR 032](../adr/032_add_minimal_typescript_frontend.md).

## Start, Stop, And Review

Start Stage 0 when the operator assigns this plan. Create
[`docs/reports/043_focused_impact_queries_and_typescript_receiver_calls_progress.md`](../reports/043_focused_impact_queries_and_typescript_receiver_calls_progress.md)
in the same commit that marks the plan in progress. Use
[`check-plan-status.sh`](../../scripts/check-plan-status.sh) and the
[Plan Readiness Gate](../agent-policy/documentation.md#plan-readiness-gate).

This is a focused AISymphony pilot. The [adoption roadmap](../design/001_project_roadmap.md#adoption-levels)
and [Plan 017](017_adoption_baseline_and_priority_selection.md) still own the
broader baseline and priority order. Stage 0 can produce local evidence. Before
changing production code in Stage 1 or 2, record the operator's decision to
start this pilot ahead of Plan 017 or the completed baseline that selects the
intervention. Record an approved priority change in MEMORY per the roadmap.
Run Stage 1 after the baseline and Stage 2 after the Stage 1 checks. Stage 2
also requires acceptance of a narrow successor ADR or an amendment to ADR 032.
Draft that decision in Stage 0.

Keep Stage 1 and Stage 2 in separate commits. Hand off the plan, progress log,
commit hashes, frozen cases, checks, and gaps for independent review. Keep the
plan in progress through review. A false fact, stale successful response,
source-data exposure, or inconsistent incremental result stops the affected
stage. Record a minimal reproduction, repair it, and rerun the affected checks
before resuming.

## Scope

- An experimental local MCP impact query over the existing semantic graph. Use
  path-qualified symbol lookup, incoming facts, and the existing call-path
  traversal internally. Keep the existing tools and response contracts.
- A TypeScript rule for `this.method(...)` in the same class, only within the
  evidence boundary specified below.
- A closure decision based on verified task answers and measured work.

The plan excludes graph storage and core-kind changes, query-time source text,
watchers, new transports, persistence, ranking or embeddings, a compiler or
SCIP runtime dependency, general receiver analysis, dynamic dispatch, callbacks
passed by value, framework expansion, and cross-language edges. Keep the latter
as potential follow-up work under [Idea 015](../ideas/015_cross_language_edges.md)
and [Follow-up 029](../followups/029_potential_impact_through_dynamic_dispatch.md).

## Stage 0. Freeze The Baseline And Rule

Use the local installed `0.2.0` and the AISymphony checkout at `7bbe3b7` as the
initial evidence. The earlier live probe used the AISymphony root with 164
current units. Freeze the actual root identity and scanner input for each
comparison, including any generated or untracked units the scanner admits.
A clean tracked export is a separate corpus with a separate baseline. Keep
private source, raw client or tool logs, and absolute host paths out of the
committed report. Use the installed tools and follow the
[TypeScript oracle policy](../agent-policy/tooling.md#typescript-frontend-addendum).
Run `./scripts/check-zig-version.sh` before any Zig or build work and use
[`.zigversion`](../../.zigversion).

| Case | Source oracle | Baseline expectation |
| --- | --- | --- |
| Direct calls | `rebuild → layoutPoints → levels` in `vscode/src/backlogGraphView.ts` and `backlogGraphLayout.ts` | A two-step `CALLS / fact` proof with current call sites. |
| Receiver call | `Backend.request` calls `this.start()` on the fallback branch in `vscode/src/extension.ts` | Both methods are indexed. The call has an unresolved target. Stage 2 should recover this link under its admitted rule. |
| Reloadable function | `layoutPoints` calls the parameter `place`, which can come from a reloaded module | Existing facts around this code remain. The pilot leaves the indirect call unresolved. No unconditional path to `positions` is inferred from the annotation or fallback branch. |
| Protocol boundary | The `backlogChanged` event crosses from Elixir into TypeScript | Record the hand-verified boundary and the graph gap. The pilot adds no exact edge by matching the event name. |

Before implementation, record expected answers and forbidden edges. Run the
current tool sequence and an independently verified targeted source-read pass
for these cases. Record useful answer elements, false facts, necessary reads,
tool calls, preflight scans, and structured response bytes. Report latency
only with its measurement context. Keep the mini baseline separate from
the broader Plan 017 comparison. Use minimal local fixtures in semidx for
reproducible code tests.

DoD: the report identifies the baseline build, root identity, case outcomes,
compiler and runtime oracle versions, expected improvement, and draft boundary
for the receiver-call ADR. An unknown baseline remains an explicit gap.

## Execution Model Recommendations

Recommended executor models and effort levels for the remaining implementation
stages (independent review excluded):

| Stage | Recommended model and effort | Rationale |
| --- | --- | --- |
| Stage 1 (`semidx_impact`) | `Gemini Helium (Medium)` | Focused execution over already-drafted code: resolve the remaining `test-mcp` failures, update documentation, replay on `AISymphony`, and commit. `Low` risks missing doc or test details; `High` is unnecessary. |
| Stage 2 (TypeScript `this.name(...)` rule) | `Gemini Neon (High)` (alternative: `Orchestrator (Neon)`; fallback: `Carbon (High)`) | High soundness bar (`0` false `CALLS / fact` claims) and subtle lexical-`this`, mutation, overload, and `Upkeep` parity invariants under ADR 034. `Orchestrator (Neon)` keeps planning/invariant checks on `Neon` and routine edits/test runs on `Helium`; escalate to `XHigh` only for a stubborn CST or `Upkeep` conflict. |

## Stage 1. Compose A Bounded Impact Answer

Implement an experimental `semidx_impact` query in the MCP consumer. Use this
request shape:

```json
{"target":{"path":"src/example.ts","name":"changed"},"from":{"path":"src/main.ts","name":"entry"}}
```

- A locator is an exact, normalized root-relative path plus exact definition
  name. An optional one-based `line` inside a declaration disambiguates it.
  Use the same eligibility and freshness rules as the existing query. Return
  `not_found`, `ambiguous` with bounded candidate locations, or
  `unavailable` when analysis of that unit is unavailable or incomplete. The
  regular preflight error still rejects a stale working copy. Directory
  traversal and paths outside the root are invalid input.
- For a resolved target, return its location, bounded incoming current
  `CALLS` and `REFERENCES` facts, and bounded unresolved mentions labelled as
  candidates. Keep identity, producer, and evidence where applicable. Prefer
  direct `CALLS` in the initial budget. Deduplicate repeated entity metadata
  while keeping distinct call sites. Retain documented output limits and
  communicate truncation by section.
- When `from` is present and both locators resolve, return the existing
  call-path outcomes and whole proof. If `from` cannot resolve, return its
  lookup outcome with the target summary. Resolve both endpoints internally in
  the same snapshot, using one normal preflight for the request. No implicit
  sync, stale success, second scan, or token supplied by the caller. If the
  path finds no proof, label any unresolved witness as an example. Prefer an
  observed unresolved name matching the requested target when it is already
  available within the same traversal budget. A matching name can guide the
  next source read. It establishes no edge.
- Reuse source-state checks, query and response budgets, and the default
  evidence-text boundary. Report availability and limits through
  `tools/list` and the documented discovery surfaces. Keep the existing text
  fallback format while [Follow-up 010](../followups/010_mcp_text_fallback_client_measurement.md)
  is open.

Verify positive and negative cases, same-name ambiguity, invalid paths,
snapshot drift, absence and unavailable analysis, budget exhaustion, and
whole-proof emission. Add a stdio test showing one scan per impact request
and parity with the established proof over the same snapshot. Update the
[MCP reference](../mcp/local_preview.md) and
[capability discovery](../../SPEC.md#mcp-capability-discovery).

DoD: a cold caller with both source locators receives the same valid proof
and the nearest relevant evidence in one graph-reading call after sync.
Demonstrate the reduction from two definition lookups and a path query to one
call on the frozen direct-call case. A negative response still exposes the
known gap and the bounded evidence available for it.

## Stage 2. Resolve A Narrow TypeScript Receiver Case

Add `CALLS / fact` only for a plain `this.name(...)` from an ordinary instance
method to the unique ordinary named private instance method declared on the
same covered class, within the local lexical `this` scope. Start with classes
without a superclass or decorators. Type-only `implements` is allowed. Reject
explicit `this` parameters, unsupported members, competing declarations,
method reassignment observed in the admitted source scope, and nested
callables with an independent `this` scope. Keep other receivers and unadmitted
constructs unresolved with a reason. The claim names the statically selected
declaration under the accepted rule. Runtime dispatch or external mutation
requires separate evidence.

Use the existing TypeScript frontend, graph kinds, evidence and reconciliation.
Check the selected declaration with the pinned compiler and run local runtime
probes for relevant controls. Type checking supplies oracle evidence for the
pilot, as specified in the [TypeScript policy](../agent-policy/tooling.md#typescript-frontend-addendum).
If the accepted `CALLS` contract and the candidate rule cannot both describe a
case accurately, keep it unresolved and bring that case to review.

Verify ordinary `this.start()` and reject unrelated same-name methods,
assignments to the member, `super`, inherited members, static or computed
members, decorators, optional chaining, shadowed or rebound `this`, and
the hot-reload `place(...)` call. Exercise edit, remove and restore of a
method and a newly ineligible class. Following sync, compare facts, unresolved
reasons and locations with a fresh index. Check both tool discovery and the
legacy call-path result.

DoD: the live receiver-call case has one current fact with the exact method
and call site. Negative fixtures produce no additional false facts. The
accepted ADR, [capability matrix](../spec/capability_matrix.md#typescript),
[`SPEC.md`](../../SPEC.md), MCP discovery, and [`MEMORY.md`](../../MEMORY.md)
describe the same scope.

## Closure And Independent Review

Run focused Zig and stdio tests first, then `zig build test-core`,
`zig build test-mcp`, `zig build test`, and `zig build preview-gate` for the
final candidate. Compare the existing tools, Stage 1 query, and Stage 2 query
on the frozen cases. Score the completeness and correctness of the answer
before counting calls, reads, bytes, or time. Show the separate benefit of
each commit. Record preflight work and any fallback the user still needs.

For review, include the exact commands and outcomes, one positive and one
negative MCP response per changed capability, stale and edit/reindex evidence,
and any skipped lane. Review checks source identity, authority for each new
fact, tool budgets, local source-data defaults, and agreement among the
constitution, ADRs, capability matrix, MCP reference, SPEC, CONFORMANCE, and
MEMORY. A passing pilot qualifies this bounded scope. Proposals to expand it
go through their own evidence and approval.

If protocol boundaries dominate the remaining hand reads on the frozen
cases, propose a separate Idea 015 pilot around `backlogChanged`, with
explicit evidence for sender, transport and receiver. If unresolved dynamic
targets dominate, propose a separate Follow-up 029 pilot. Leave the broad
adoption decision to Plan 017 and the operator.
