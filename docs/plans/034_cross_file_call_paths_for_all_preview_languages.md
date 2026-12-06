---
title: "Qualify cross-file call paths for all seven preview languages"
doc_type: "plan"
lifecycle: "active"
status: "planned"
agent_action: "reference_for_context"
updated: "2026-12-06"
---

# 034: Qualify Cross-File Call Paths For All Seven Preview Languages

## Goal And Scope

For this plan, level 3 means that a synchronized local preview can return
at least one reproducible `semidx_call_path` with an exact `CALLS` step
across two source files, under recorded analysis options and visibility
rules. One direct cross-file step qualifies. Record breadth separately in
the [capability matrix](../spec/capability_matrix.md). The level here
describes the demonstrated call family. The existing Python onboarding
levels and product adoption levels keep their own meanings.

Qualify the existing families in Java, Kotlin, Python, Elixir, and Zig.
Deliver Swift through [Plan 025](025_swift_member_calls_within_swiftpm_targets.md).
Add the Clojure alias family proposed in
[ADR 028](../adr/028_clojure_aliased_calls_within_a_closed_source_root.md).
Reuse the `CALLS` kind and [bounded call path query](../adr/027_explain_impact_with_bounded_call_paths.md).
Keep build-aware call resolution, dynamic dispatch, broader grammar coverage,
and percentage or release claims outside this plan. A scoped opt-in run
qualifies when the row states its option and assumptions.

Open `docs/reports/034_cross_file_call_paths_for_all_preview_languages_progress.md`
at the first executed stage and record the measured revision there. The
existing application work remains the source of priorities for widening the
families beyond this milestone.

## Stage 0: Freeze And Replay The Existing Cases

Use a fresh local `semidx-mcp` at the checked-out Zig pin. Freeze the root,
revision or fixture inputs, options, endpoint paths and names, and expected
declaration and call-site ranges before querying each case. Reuse existing
fixtures or copy the smallest existing integration scenario into a disposable
root. Record exact source inputs for a copied case so another developer can
replay it.

| Language | Starting case | Required scope |
| --- | --- | --- |
| Java | Plan 032 `multi_hop`, `SingleRouterChain.route` to `RouterSnapshotSwitcher.setSnapshot` on pinned Dubbo. A reduced case may use the same admitted Java receiver rule. [Existing request](../reports/032_bounded_call_paths_evidence/dubbo_requests.json) | Derived Java source-root visibility. |
| Kotlin | Fixture `r2-comp-a-import-alias`, `rule2ImportAlias` to `top`. [Existing label](../../fixtures/kotlin-cross-file/labeled_queries.json) | `--kotlin-closed-root compilation_a --kotlin-closed-root compilation_b`. |
| Python | Existing `consumer.py:run` to `pkg/sub.py:ping` case with `from pkg import sub` and empty `pkg/__init__.py` and `pkg/__init__.pyi`. [Existing integration tests](../../tests/vertical_slice_test.zig) | Indexed Python package and module. |
| Elixir | Existing `lib/service.ex:App.Service.run` to `lib/helpers.ex:App.Helpers.format` case using `import App.Helpers`. [Existing integration tests](../../tests/vertical_slice_test.zig) | A closed open import inside the same application scope. |
| Zig | `session.zig:run` to `wire.zig:writeString` on the existing local-import fixture. [Existing caller](../../fixtures/vertical-slice/zig/imports/session.zig) | Literal relative local `@import`. |

For each case, start the server on the frozen root, run `semidx_sync`, resolve
both endpoint definitions, and call `semidx_call_path` with their shared
snapshot token. Verify `found`, the declared steps, source locations,
`fact`, `current`, and producer. Record the result and a known coverage
boundary per language. A response or search limit is a distinct outcome.
If a case fails, reduce it against its owning rule and record the reason.
Keep that row pending if the admitted family cannot be reproduced. Repair a
regression through its owning plan or follow-up.

## Stage 1: Deliver The Existing Swift Plan

Review [ADR 022](../adr/022_swift_member_calls_within_swiftpm_targets.md).
Once the operator accepts it, run Plan 025 through closure and reference its
own progress log here. Select one same-target class or struct member call
whose declaration is in another file. Reuse its provider edit or removal
history. In the Plan 034 replay, observe the path before the edit, its
withdrawal, and recovery after restoring the provider. Swift Stage 1 of
Plan 025 remains gated by ADR 022. Stage 0 and the Clojure oracle can proceed
while that decision is pending.

## Stage 2: Deliver The Clojure Alias Slice

Freeze a three-file oracle in a single source root under
`fixtures/clojure-cross-file/`, with
`demo/caller.clj:run` calling `p/value`, `demo/provider.clj:value` named by
the alias, and `demo/other.clj:value` as a decoy. Pin the Clojure runtime,
JDK, and classpath. Reproduce the selected Var's namespace and declaration
metadata with `ns-resolve` in the caller namespace, then compile and call
the fixture. Change the provider to `defn-` and use a fresh JVM for the
negative. Keep compiler and parser versions separate. Clojure 1.12.6 is
the planning oracle for the positive and private twin.

Apply the readiness gate to the proposed rule and its inputs. Implement
after [ADR 028](../adr/028_clojure_aliased_calls_within_a_closed_source_root.md)
is accepted. A parser or oracle disagreement stops that rule until the ADR
and fixture agree. Stage 1 may proceed on its own decision. Integrate Swift
and Clojure changes to shared dispatch and upkeep files in separate commits.

1. Wire the optional root through `src/mcp/main.zig`, `src/mcp/root.zig`,
   and index initialization. Reuse existing path validation and scan safety
   behavior where their contract matches. Keep the disabled path covered by
   the current Clojure fixture and MCP startup tests.
2. Add Clojure source-root lookup and dependency tracking at the frontend
   boundary. Use `src/frontends/clojure.zig` for declaration and call forms,
   the dispatch in `src/frontends/root.zig` for analysis context, and
   `src/root.zig` for the upkeep hooks. A lookup binds the provider path
   before reading its current declaration. Reuse the existing external graph
   target and invalidation APIs. Keep the alias rule separate from the local
   symbol decision so the current `let` and macro suppression stays in force.
3. Replay addition, removal and recovery of the provider, and retargeting of
   the alias to the decoy. Compare the incremental and fresh results by
   path, symbol, resolution and call site. Record which readers are
   reanalyzed after a provider change and an unrelated edit.

## Risk-Based Verification

| Requirement | Main risk | Lowest sufficient proof |
| --- | --- | --- |
| A Clojure alias names one current public declaration | A decoy, private Var, stale or missing provider, or unsupported syntax becomes a fact | Focused frontend integration with the oracle positive, private twin, qualifier decoy, and stale or unavailable provider. Preserve the existing lexical-scope cases. |
| Readers track successful and missing provider lookups | A dynamic edit leaves a withdrawn target visible or a restored target unresolved | One edit history in `tests/vertical_slice_test.zig` covering add, remove, restore and retarget against a fresh index. Check an unrelated edit in the same history. |
| The Clojure option scopes the new resolution | Unsafe path or default-mode regression | Startup smoke for an invalid root, and the same fixture with the option omitted and enabled. Confirm unchanged `source_state_id` for the same scan. |
| Swift follows its verified target boundary | Cross-target assertion or stale extension target | Plan 025's compiler and edit-history proof, plus one path replay using that fixture. |
| Existing languages still reach an exact cross-file target | Endpoint mix-up or incomplete query counted as a path | One real local stdio replay of the frozen request per language. Reuse the recorded cases and default candidate budget. |

Before source or build changes, run `./scripts/check-zig-version.sh`.
For source changes, run focused cases, `zig fmt --check build.zig src tests`,
and `zig build test --summary all`. At closure run parser-free
`zig build test-core -Dgrammars-dir=/nonexistent -Dtree-sitter-prefix=/nonexistent --summary all`,
`zig build test-mcp --summary all`, `zig build preview-gate`,
`./scripts/check-plan-status.sh --check` and `./scripts/check-register-status.sh --check`.
Prepare compiler oracle inputs locally. Ordinary Zig verification uses the
labeled fixture and existing parser setup.

## Stage 3: Qualify All Seven And Close

Replay the seven frozen paths with one final ReleaseSafe binary. For Swift
and Clojure, replay the withdrawal and recovery sequence and record fresh
index parity. Report one row per language with the corpus or fixture,
documented scope, exact endpoints, outcome, and known unsupported family.
Record the binary revision and Zig, parser and applicable oracle versions.
Use these rows as capability evidence for the local preview.

The plan closes when all seven rows include a confirmed cross-file step,
the two new families have the required negative and edit evidence, the
independent review accepts closure, and plan and log are `completed`.
Keep incomplete rows visible and the plan open until their evidence is
available.

## Drift Control

The constitution, `CORE.md`, and existing `CONFORMANCE.md` scenarios cover
`CALLS`, resolution, and fresh-index parity. The proposed Clojure behavior
belongs to ADR 028 and its implemented capability entry at closure. Update
the Clojure capability matrix, `SPEC.md` implemented-slice row, local preview
launch and scan-identity documentation, `MEMORY.md`, and the relevant notes in
Follow-up 008 when that rule ships. Plan 025 owns Swift's equivalent updates.
At closure link the seven replay rows from the capability matrix. Keep any
new lasting vocabulary with its established owner. The milestone label stays
in this plan and its evidence.
