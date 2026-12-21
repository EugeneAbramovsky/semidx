---
title: "Zig container and typed receiver calls"
doc_type: "plan"
lifecycle: "completed"
status: "completed"
agent_action: "historical_reference_only"
updated: "2026-12-20"
---

# 038 Zig Container And Typed Receiver Calls

Make the default MCP preview answer impact questions about Zig code that uses
namespaced functions and methods on parameters with an explicit type. Use
semidx itself for the real-source replay. Zig starts at 4/10 in the
[call coverage scale](../spec/capability_matrix.md#call-coverage-scores).
Target 6/10 after the namespace slice and 7/10 after typed receivers. Recompute
the score from demonstrated capabilities at closure.

[Follow-up 006](../followups/006_zig_cross_unit_and_member_calls.md) tracks the
gap. [ADR 006](../adr/006_allow_narrow_zig_member_definitions_and_local_import_calls.md)
admits the existing definitions and relative imports and explicitly excludes
the proposed call rules. Start with Stage 0 and open the
[progress log](../reports/038_zig_container_and_typed_receiver_calls_progress.md).
Start implementation after the Stage 0 decision is accepted.

## Scope And Boundaries

| Slice | Proposed coverage |
| --- | --- |
| Container-qualified calls | Resolve `Container.f(args)` and `alias.Container.f(args)` when the qualifier denotes a unique supported file-level `const` bound directly to a named struct and the direct member is a unique covered `fn`. The imported case uses the existing literal relative `@import` rule and requires a visible container and member. Cover ordinary value arguments. |
| Typed receivers | Resolve `parameter.f(args)`, including `self.f(args)`, when a parameter's explicit type is `T`, `*T`, or `*const T`, and `T` is a supported same-file struct name or `alias.T`. Establish the direct member and its receiver slot from the declaration and check the allowed receiver shape and argument count. The fact targets the declared function. |
| Provider changes | Existing provider dependencies cover present units. Track an absent relative provider by exact normalized root-relative path so an add or move to that path wakes eligible readers on repository scan. Apply this to existing local-import calls and the new call families. |
| Discoverability | Report the enabled rules and their supported forms and limits in full `semidx_health`. Identify the applied rule in full result evidence. Report the reason for unresolved calls and parser unavailability using the existing MCP paths. Both rules run by default where the Zig frontend is available. |

The first slice covers structs. Value fields and chains such as
`self.index.publish()`, inferred or aliased types, nested containers,
`anytype` receivers, computed callees, generic or comptime-dependent target
selection, and named imports such as `@import("semidx")` stay unresolved or
unsupported. A real card blocked on one of these cases is evidence for a
successor. New graph kinds, changes to public tool arguments, and a compiler
dependency at runtime are outside this plan.

## Stage 0: Freeze The Cases And Approve The Rules

Pin the baseline source commit, one executable, and the compiler from
`.zigversion`. Use an isolated copy of semidx. Record three to five real
questions before measuring results. For each, record the source and goal
definitions, expected call sites and targets, and the question a developer
needs answered. Start with these candidates:

| Candidate | Question | Call to verify |
| --- | --- | --- |
| Startup and closed roots | Does server startup use the closed-root status collector? | [Server.init](../../src/mcp/root.zig) calls `sync.PublishedRoots.capture` in [sync.zig](../../src/mcp/sync.zig). |
| Request handling | Can a request reach the modern dispatch from line handling? | `Server.handleLine` calls `self.respond`, which calls `self.dispatchModern`. |
| Sync test helper | What handler does a refresh request use? | `refreshOnce(server: *Server, ...)` calls `server.handleLine`. |

Record the baseline over stdio with `semidx_find_definitions`,
`semidx_references` and `semidx_call_path`. Identify the first missing edge
for each route. Record unrelated boundaries, including the `anytype` handler
in [stdio.zig](../../src/mcp/stdio.zig), where they affect the result. Measure
initial index time and edit reanalysis counts on the same checkout, with
repeated runs in one build mode.

Write minimal compiler probes that force analysis of each call and make target
choice observable through a distinctive result or a nameable declaration in
compiler output. Check supported types, private versus public declarations,
shadowed or conflicting bindings, same-name decoys, function-valued fields,
receiver pointer and const compatibility, and invalid receiver or argument
shapes. Use the pinned compiler for decisions about the admitted subset.
[Zig Language Reference](https://ziglang.org/documentation/master/#struct)

Submit a decision that extends ADR 006, with the accepted AST shapes, the
visibility and applicability checks, the provider read and invalidation
rules, and refusal cases. Map each rule to a positive and neighboring
negative probe. If the probes contradict a proposed form, narrow it and
update this plan before seeking acceptance. If the probes fail to justify
either required family, or if the frozen cards contain no useful in-scope path
across files, record the blocker and request a scope decision. Resume Stage 1
from the accepted decision and the committed baseline.

## Stage 1: Resolve Container-Qualified Calls

Extend [the Zig frontend](../../src/frontends/zig.zig) and its
[repository context](../../src/frontends/root.zig) to read direct members
from current, exact container definitions. Require lexical authority over the
qualifier and member. Treat unproven visibility, conflicting bindings,
ambiguous declarations, and parse or scan uncertainty relevant to lookup as
unresolved. Reuse the existing definition identity and dependency machinery.

Implement the absent-provider path read for repository scans. Replace a read
when the importer changes and remove it when the importer is removed. Use a
bounded lookup keyed by the exact path. A file addition at another path must
leave the reader alone. Prove with the same importer that a provider can be
added, removed, and returned without changing the importer. Preserve the
previous bare and `alias.f(args)` resolution where it already applies.

Add MCP discovery and evidence for the namespace rule in the same stage.
Record fixture and repository edit-history results before and after the
change for both namespace forms. Cover visibility, alias shadowing, duplicate
or unknown declarations, ordinary arguments, and the absent-provider
regression before moving to Stage 2.

## Stage 2: Resolve Explicitly Typed Receiver Calls

Use the parameter's proven lexical binding and declaration type at the call
site. Use Stage 1 lookup for the owner and direct member. Reject uncertain
receiver or callee shape, shadowing, and callable fields. Cross-file facts use
the same provider dependency and current-definition checks as Stage 1.

Stage output is fixture coverage for value, mutable-pointer, and const-pointer
receivers, with same-file and relative-import cases. Include neighboring
compiler probes for a same-name decoy, an incompatible receiver slot, and a
new binding that changes lookup. Verify that a provider-side signature,
visibility or owner change updates resolution, and that body-only changes
preserve member identity where correspondence is established. Extend MCP
discovery and evidence to the receiver rule. Verify both rules in the default
configuration and with Zig analysis unavailable.

## Stage 3: Replay And Close

Replay all frozen cards through one ReleaseSafe stdio binary in its default
configuration. Prove a `fact` and `current` path on both a real relative-import
case and a real typed-receiver case. Keep the unmatched cards and reasons in
the report. On the replay copy, remove or change a callee, sync, observe the
path disappear, restore it, sync and observe it return. At each step compare
with a fresh process by source location, owner, target and resolution. Look up
IDs and snapshot tokens separately for each process. Record any newly
reanalyzed units and the same initial-index measurements as Stage 0.

Review the result before closure. Any wrong target, stale fact returned as
current, unexplained divergence from a fresh index or regression in an
existing supported call blocks closure. Update the capability matrix, MCP
reference, README score and one replayable example, MEMORY.md and
Follow-up 006. Keep the follow-up open for the remaining scope, or link the
remaining cases to successor records before closing it. Review plan and ADR
links and lifecycle statuses together. The next distribution can include this
work and satisfy [Follow-up 031](../followups/031_mcp_registry_listing_namespace_case.md)
through its own release verification.

## Verification Matrix

| Guarantee | Failure risk | Lowest sufficient level | Boundary proof | Negative or bypass case | Evidence |
| --- | --- | --- | --- | --- | --- |
| Exact namespace and receiver targets | Wrong owner, accidental callable field or private target | Compiler probe and frontend fixture | Same-file and relative-import calls with value arguments and an explicit receiver | Decoy, shadowing, wrong receiver slot, duplicate, private target, computed value | Pinned `zig test` probes and cases in [vertical slice tests](../../tests/vertical_slice_test.zig) |
| Incremental equivalence and identity | Missing edges after file creation, stale targets, overbroad reanalysis | Repository edit-history integration | Missing, add, retarget, break, remove, restore, move into the exact path. Compare with a fresh index at every step | Unrelated path does not wake the reader. Failed reconcile retains a consistent published state | Reuse the Zig import edit-history harness and existing failure-injection seam if ownership paths change |
| MCP discovery and real paths | Rule is hidden, refusal misreported, or path joins snapshots | Stdio runtime smoke | Full health before source lookup, exact rule evidence and found path before and after restoration | Zig parser unavailable, uncertain lookup unresolved, broken path gives `no_path` without exhausting the query budget | Stage 3 request/response slices, `zig build test-mcp`, `zig build preview-gate` |
| Existing behavior | Broader lookup changes old Zig results or affects other languages | Existing regression lanes | Keep the relative `alias.f` replay and parser-free core | Outside-root and case-mismatched paths cannot supply a target | `zig build test-core`, `zig build test`, `zig fmt --check build.zig src tests` |

Before Zig work run `./scripts/check-zig-version.sh`. Use the existing local
tree-sitter runtime and pinned grammars for verification. Indexing and normal
MCP use run offline and do not invoke Zig. Run
`./scripts/check-plan-status.sh` and `./scripts/check-register-status.sh`
when closing the plan.
