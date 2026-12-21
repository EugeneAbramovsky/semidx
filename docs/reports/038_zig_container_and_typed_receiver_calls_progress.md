---
title: "Zig container and typed receiver calls progress"
doc_type: "progress_log"
lifecycle: "completed"
status: "completed"
agent_action: "historical_reference_only"
updated: "2026-12-20"
---

# 038: Zig Container And Typed Receiver Calls Progress

Progress log for
[Plan 038](../plans/038_zig_container_and_typed_receiver_calls.md).

## Preconditions And Plan Readiness Gate, 2026-12-06

| Item | State |
| --- | --- |
| Baseline revision | `f8b63fd` on `dev`, clean working tree |
| Toolchain | `./scripts/check-zig-version.sh`: Zig 0.17.1 matches the pin; tree-sitter CLI 0.26.3; Zig grammar checkout `6479aa1` |
| Executable | `zig build install -Doptimize=ReleaseSafe -p <scratch>` at `f8b63fd`: `semidx-mcp 0.1.0-preview.5`, default call path budget 100,000 |
| Replay root | `git archive f8b63fd` extracted to a scratch directory outside the repository: 149 source units, 99 of them Zig |
| Overlapping work | Plans 015, 017, 033, 035 and 036 are unfinished; none has uncommitted edits here, and none touches the Zig frontend |

No hard fail remains. Stage 0 has a documented stop: Stage 1 starts only after
the operator accepts the decision Stage 0 submits. Drift control at readiness:
[ADR 006](../adr/006_allow_narrow_zig_member_definitions_and_local_import_calls.md)
is extended rather than changed; the
[capability matrix](../spec/capability_matrix.md#zig), MCP reference,
`MEMORY.md`, and [Follow-up 006](../followups/006_zig_cross_unit_and_member_calls.md)
describe the ADR 006 subset and are updated at closure, as the plan's Stage 3
requires; [SPEC.md](../../SPEC.md#mcp-capability-discovery) owns the discovery
requirement the plan applies; `GLOSSARY.md` already defines *reader hint* and
*provider source unit*, and ADR 031 records that it owns the Zig terms it
defines.

Execution decisions inside the plan's boundary:

- **Replay driver.** A disposable POSIX `sh` script outside the repository,
  with `jq`, following the Plan 034 procedure. It starts one
  `semidx-mcp --root <copy>` process with stdin and stdout on two FIFOs and
  sends `2026-07-28` `tools/call` requests one line at a time, reading one
  response line after each: `semidx_sync {}`; then, per card,
  `semidx_find_definitions {name, path, resolution: "fact"}` for each
  endpoint, keeping the one definition whose `container_path` joined by `.`
  equals the card's container; it requires both lookups to return the same
  `snapshot.token`; then `semidx_references` with `direction: "outgoing"` on
  the source and `"incoming"` on the target, both `detail: "full"`; then
  `semidx_call_path {from_entity_id, to_entity_id, snapshot_token}` with no
  `max_hops`. It closes stdin and requires exit status 0.
- **Measurement driver.** The same request helper over a fresh copy of the
  replay root. Initial index time is the wall time from starting
  `semidx-mcp --root <copy> </dev/null` to its exit, five runs. Reanalysis
  counts are the `scan` fields of `semidx_sync` in one process after each
  edit: A, a comment line added inside `PublishedRoots.capture` in
  `src/mcp/sync.zig` and then removed; B, a comment line added in
  `refreshOnce` in `src/mcp/root.zig` and then removed; C, a new
  `src/mcp/zz_plan038_probe.zig` declaring one `pub fn` and then removed.
  Three blocks, ReleaseSafe.
- **Compiler probes.** Kept as Markdown in the
  [evidence file](038_zig_container_and_typed_receiver_calls_evidence/README.md),
  not as `.zig` files, so they do not join this repository's index.

## Stage 0: Freeze The Cases And Approve The Rules

Status: **completed**. On 2026-12-06 the operator instructed to proceed through
every stage up to the final review, which this log takes as acceptance of
[ADR 031](../adr/031_resolve_zig_container_qualified_and_typed_receiver_calls.md)
as revised in `c608a44`, with `Self = @This()` receiver slots still excluded.

### Frozen Cards

Fixed in the driver's card file, with these expectations read from the source
at `f8b63fd`, before the first request was sent.

| Card | Question | Source definition | Goal definition | Expected calls on the route | Family |
| --- | --- | --- | --- | --- | --- |
| C1 Startup and closed roots | Does server startup use the closed-root status collector? | `Server.init`, `src/mcp/root.zig:123` | `PublishedRoots.capture`, `src/mcp/sync.zig:36` | `sync.PublishedRoots.capture(gpa, &index)` at `root.zig:174`; 1 hop | Imported container-qualified (`sync` is `pub const sync = @import("sync.zig")`) |
| C2 Request handling | Can a request reach the modern dispatch from line handling? | `Server.handleLine`, `root.zig:248` | `Server.dispatchModern`, `root.zig:300` | `self.respond(...)` at `root.zig:254`, then `self.dispatchModern(arena, &s, request)` at `root.zig:285`; 2 hops | Typed receiver, `self: *Server`, same file |
| C3 Sync test helper | What handler does a refresh request use? | `refreshOnce`, `root.zig:2981` (top-level) | `Server.handleLine`, `root.zig:248` | `server.handleLine(refresh_line, &out.writer)` at `root.zig:2983`; 1 hop | Typed receiver, `server: *Server`, top-level function |
| C4 Stdio boundary | Does `Server.serve` reach `Server.respond`? | `Server.serve`, `root.zig:234` | `Server.respond`, `root.zig:276` | `stdio.serve(self, in, out)` at `root.zig:235` is already a fact; `handler.handleLine(line, out)` at `src/mcp/stdio.zig:42` goes through `handler: anytype` | Out of scope: expected `no_path` before and after |

`Server.respond` and `Server.dispatchModern` are non-`pub` members, called
within their own file.

### Baseline Replay

Driver run against the `f8b63fd` executable and root. Every lookup returned
exactly one definition and one shared token; the process exited 0 and wrote
only its two startup and shutdown lines to stderr.

| Card | Outcome | Inspected candidates | First missing edge | Baseline resolution of that edge |
| --- | --- | --- | --- | --- |
| C1 | `no_path` | 30 | `root.zig:174` | unresolved, designator `{name: "capture", qualifier: "sync.PublishedRoots"}`: "the callee is not a bare name or a name qualified by a local import alias; field, method, namespace, and computed callees are not resolved" |
| C2 | `no_path` | 44 | `root.zig:254` | unresolved, designator `{name: "respond"}`: "the qualifier is a parameter or local binding in the enclosing function, and calls through values are not resolved"; `root.zig:285` is the same |
| C3 | `no_path` | 8 | `root.zig:2983` | unresolved, designator `{name: "handleLine"}`, same explanation as C2 |
| C4 | `no_path` | 10 | `stdio.zig:42` | unresolved through `handler: anytype`; the reported `unresolved_example` is the first unresolved call reached, `in.takeDelimiter` at `stdio.zig:21` |

`semidx_references` on each goal listed no incoming relationship and the
expected call sites only as `unresolved_mentions`: `capture` from `init:174`
(and `run:182`), `dispatchModern` from `respond:285`, and `handleLine` from
`refreshOnce:2983` among five mentions.

### Baseline Measurements

| Measurement | Block 1 | Block 2 | Block 3 |
| --- | --- | --- | --- |
| Initial index, 5 runs (s) | 0.326, 0.320, 0.320, 0.318, 0.322 | 0.333, 0.320, 0.323, 0.322, 0.325 | 0.335, 0.323, 0.323, 0.324, 0.324 |

Reanalysis counts were identical in all three blocks:

| Step | `changed` | `added` | `removed` | `analyzed` | `invalidated` |
| --- | --- | --- | --- | --- | --- |
| Initial sync (no change) | 0 | 149 | 0 | 185 | 36 |
| A provider body edit, `sync.zig` | 1 | 0 | 0 | 2 | 1 |
| A restore | 1 | 0 | 0 | 2 | 1 |
| B importer body edit, `root.zig` | 1 | 0 | 0 | 1 | 0 |
| B restore | 1 | 0 | 0 | 1 | 0 |
| C add unrelated Zig file | 0 | 1 | 0 | 1 | 0 |
| C remove it | 0 | 0 | 1 | 0 | 0 |

The initial sync reports the startup scan because nothing changed since it.

### Compiler Probes And Grammar Shapes

Twenty-eight probes on Zig 0.17.1 and the pinned grammar's parameter-type
shapes are in the
[evidence file](038_zig_container_and_typed_receiver_calls_evidence/README.md).
All positive probes select the intended declaration over a same-name decoy.
The findings that shaped the decision:

- A declaration alias `const f = other;` inside a struct is callable as
  `x.f()` (n14), so only a name declared once, as a `fn`, is a member target.
- A function-valued field wins `x.f()` (p05), and a field and a declaration
  cannot share a name (n05).
- Receiver adjustment: a value or `*const T` receiver cannot fill a `*T` slot
  (n06, n07); optional and double pointers do not adjust (n11, n12); a slot
  written as `Self = @This()` or `anytype` compiles (p06) but is not a written
  owner name, so it stays outside the rule.
- Non-`pub` members and containers are invisible across files (n01, n02, n13).
- Zig rejects locals, parameters and captures that shadow a declaration or the
  receiver parameter (n03, n04, n15, n16), and an inner container declaration
  that collides with an outer one in use (p07). A declaration only the
  enclosing container makes is what the name means there (p09). Fields are
  not in lexical scope: a field named like a top-level container or like a
  parameter changes neither (p08, p10).
- Zig analyzes only referenced bodies (n17); `usingnamespace` no longer parses
  (n18).
- The pinned grammar parses `*alias.T` as `(*alias).T` and cannot parse
  `noalias`; the decision names the exact shapes it accepts.

### Decision Submitted

[ADR 031](../adr/031_resolve_zig_container_qualified_and_typed_receiver_calls.md)
(`proposed`) extends ADR 006 with the accepted AST shapes, the visibility and
applicability checks, the provider read and invalidation rules, and the
refusals, and maps each rule to a positive and a neighboring negative probe.
The probes contradict no form the plan proposes. They make the following
explicit; each narrows the plan's wording and none changes its scope, so the
plan text stands:

- the receiver slot must be written with the owner's own name (`T`, `*T`,
  `*const T`), not through `@This()` aliases or `anytype`;
- the receiver parameter carries no `comptime` modifier, and only `*` and
  `*const` pointers qualify;
- a member target must be the only declaration of its name in the struct, and
  a `fn` with a body;
- the absent-provider rule applies to repository scans; units added one at a
  time keep the documented order dependence.

The frozen cards contain a useful in-scope cross-file path (C1) and two
typed-receiver paths (C2, C3), so no scope decision is needed.

### ADR 031 Revision Before Acceptance, 2026-12-06

Operator review asked whether leaving the p07 case unresolved is right. It
is: Zig rejects the name as ambiguous, so no target exists and any fact would
be false. Probes p08-p10 then showed that the first draft over-refused. Its
shared check and its receiver-name check counted every member of the enclosing
container, fields included, although fields are not in lexical scope. A
receiver parameter named like a field of its container, a common Zig style
(`Server.init` takes `options` and `Server` has a field `options`), would have
stayed unresolved although Zig resolves it exactly. The operator approved the
revision:

- both checks count only the enclosing container's `fn`, `const`, and `var`
  declarations, not its fields (p08, p10);
- a refusal for a container declaration names its case: ambiguous with the top
  level (p07) or a nested declaration outside the rules (p09);
- p08-p10 join the evidence file and the ADR's rule-to-probe table.

The existing ADR 006 bare-call rule counts fields the same way. That is
implemented behavior outside this plan's scope, recorded in
[Follow-up 006](../followups/006_zig_cross_unit_and_member_calls.md) rather
than changed here.

### Verification

| Command | Result |
| --- | --- |
| `./scripts/check-zig-version.sh` | Zig 0.17.1 matches the pin |
| `zig build install -Doptimize=ReleaseSafe -p <scratch>` at `f8b63fd` | built in 46 s wall time |
| Replay driver, cards C1-C4 | all four `no_path`, exit 0 |
| Measurement driver, three blocks | values above, exit 0 each |
| `zig test` on each probe | results in the evidence file |
| `tree-sitter parse --cst` on the shape files | shapes in the evidence file |

No source file changed in Stage 0, so no build lane was rerun.

## Stages 1 And 2: Container-Qualified And Typed Receiver Calls, 2026-12-06

Status: **completed**, pending the final review in Stage 3.

The two stages landed in one change: Rule 3 reuses Rule 1 and Rule 2's owner
and member lookup, and the provider labels both rules read are written in one
pass over each container. The plan's stage outputs are each met below.

### What Changed

| Area | Change |
| --- | --- |
| [`src/frontends/zig.zig`](../../src/frontends/zig.zig) | Producer `plan-038`. Containers carry `is_struct` and `exported`; a container scope separates fields from declarations; each member `fn` gets a summary (direct callable member, parameter count, receiver slot) and, when exported, the labels `zig.export = callable`, `zig.parameters`, `zig.receiver`; `pub const` structs declared once get `zig.export = container`. The call decision adds Rule 1 (`S.f`), Rule 2 (`alias.S.f`), and Rule 3 (`p.f` through a parameter), each with its own resolution method naming the rule, and an explanation for every refusal. ADR 006's bare and `alias.f` rules keep their checks and messages. The coverage note names all four rules |
| [`src/frontends/zig_imports.zig`](../../src/frontends/zig_imports.zig) (new) | Exact-path reader hints: importer reads replaced on each analysis and dropped on removal; one aspect per live Zig unit under its own path |
| [`src/frontends/root.zig`](../../src/frontends/root.zig) | `zigContext` records absent import paths and reads exported structs and members with their labels |
| [`src/root.zig`](../../src/root.zig) | `Upkeep` files Zig path aspects and owes their readers a pass; scan and index removals forget an importer's reads; a Zig unit's path change marks both exact paths changed |
| Tests | Frontend unit tests in `src/frontends/root.zig` and `src/frontends/zig_imports.zig`; vertical slice tests for the rule table, the absent-provider history, `Index.addUnit`, provider-side edits, and a provider whose analysis is not current; an MCP test for discovery and rule evidence in `src/mcp/root.zig` |
| Fixtures | `zig/imports/session.zig` header comment only |

Existing expectations that changed, each because the call now resolves under
ADR 031 or its refusal names a more precise check:

- `greeter.greet()` through `greeter: Greeter` in `zig/greeter.zig` is a fact
  to `Greeter.greet` (3 call facts, not 2).
- In `zig/imports/session.zig`, `self.flush()` and `wire.Frame.encode(...)` are
  facts (7 call facts, not 5); `shadowed(wire: anytype)` and `stop(wire: u8)`
  are refused because a top-level declaration has the receiver's name;
  `std.debug.print` has the shape `alias.S.f` and is refused as a package
  import.
- The fixture corpus has 437 facts and 63 unresolved assertions instead of 427
  and 73, the same 500 assertions: eight `greeter.greet()` calls (the fixture
  and edit variants 01, 02, 03, 04, 06, 07, 09) and the two `session.zig`
  calls. The test's comment records the account.
- `pub const Shape = struct` and its `pub fn member` now carry
  `zig.export`; the test for exports was extended rather than weakened.
- The test that pinned Plan 006's missing-provider false negative was replaced
  by the absent-provider edit history below.

### Verification Matrix Coverage

| Guarantee | Evidence |
| --- | --- |
| Exact targets, decoys, and refusals | "zig container-qualified and typed receiver calls resolve exactly where the compiler probes do": 19 facts, each with its rule's method, and 20 refusals, each tied to a probe (p01-p10, n01, n02, n05-n08, n10-n15) |
| Absent provider | "a zig importer of an absent path is reanalyzed when a unit appears at exactly that path": an unrelated path wakes nobody (0 invalidated); add, remove, return, move away and back into the exact path each invalidate the importer once and agree with a fresh index; removing the importer drops its reads |
| One-at-a-time indexing | "a zig importer added one unit at a time before its provider finds it when the provider is added" |
| Provider-side edits | "provider-side signature, visibility, and owner edits update zig member calls without editing the importer": body, signature, visibility, owner, and restore edits, each with 1 invalidated unit, a fresh-index comparison of every call fact, and member identity kept |
| Provider not current | "zig member call rules offer no target while a provider's analysis is not current, and recover with it" |
| Discovery and evidence | "full semidx_health names the zig call rules, and a zig fact's full evidence names the rule that produced it" |
| Existing behavior | The ADR 006 tests still pass unchanged except for the expectations listed above |

### Verification

| Command | Result |
| --- | --- |
| `./scripts/check-zig-version.sh` | Zig 0.17.1 matches the pin |
| `zig fmt --check build.zig src tests` | clean |
| `zig build test-core --summary all` | 6/6 steps succeeded |
| `zig build test-core -Dgrammars-dir=/nonexistent --summary all` | 6/6 steps succeeded |
| `zig build test --summary all` | 26/26 steps succeeded, every test passed |
| `zig build test-mcp --summary all` | 15/15 steps succeeded; 116 of 117 tests passed, 1 skipped (as before) |
| `zig build preview-gate` | exit 0; every `gate: hard pass`, no `gate: FAIL`; repository-copy refresh failure injection ran (32 failure points, 29 rebuilds) |

Verification gap: the configuration with no Zig parser could not be produced
in this build. A parse budget was tried as a stand-in and exposed finding F1
below, so the not-current provider test uses an unparsable provider instead.
Both reach the same branch: a provider that is not current offers no target.
When the parser itself is missing, `Analyzer.analyze` returns before the Zig
frontend runs, so no rule can produce a fact (code reading, not a test).

### Findings

| ID | Finding | Evidence | Disposition |
| --- | --- | --- | --- |
| F1 | Pre-existing, outside this plan: after a parse cancelled by the analyzer's byte budget, the next unit parsed with the same parser is read as a continuation of the cancelled document. A unit `pub fn b() void {}` analyzed after a cancelled one was recorded as current with `confirmed_absence: the source unit parsed and declares no top-level function or container`, a false claim. tree-sitter documents that a cancelled parse resumes unless `ts_parser_reset` is called; `Parser.parse` in `src/frontend/tree_sitter.zig` does not call it. With the default 8 MiB budget it needs a unit above 8 MiB in the same process. | A temporary test indexing `small_first.zig`, a padded `big.zig` over a 4096-byte budget, then `small_after.zig`; removed after the observation | **open**: raised to the operator; not fixed here |

## Stage 3: Replay And Close

Status: **completed**, 2026-12-20, after one review fix cycle.

Binary: `zig build install -Doptimize=ReleaseSafe -p <scratch>` at `1bad47f`,
`semidx-mcp 0.1.0-preview.5`, default configuration. Root: the same
`git archive f8b63fd` copy as Stage 0, so the frozen cards read the same
source.

### Frozen Cards

The Stage 0 driver, unchanged. Every lookup returned one definition and one
shared token; the process exited 0 with only its startup and shutdown lines on
stderr.

| Card | Baseline | Now | Path |
| --- | --- | --- | --- |
| C1 | `no_path`, 30 candidates | `found`, 1 hop, 24 candidates | `init` (`root.zig:123`) > `capture` (`sync.zig:36`), call at `root.zig:174`, `fact`, `current`, method "container-qualified rule (ADR 031 rule 2)" |
| C2 | `no_path`, 44 | `found`, 2 hops, 16 | `handleLine` > `respond` > `dispatchModern`, calls at `root.zig:254` and `root.zig:285`, `fact`, `current` |
| C3 | `no_path`, 8 | `found`, 1 hop, 2 | `refreshOnce` > `handleLine`, call at `root.zig:2983`, `fact`, `current` |
| C4 | `no_path`, 10 | `no_path`, 10 | Unchanged, as frozen. `handler.handleLine` at `stdio.zig:42` stays unresolved: "the qualifier is a parameter whose written type is not a struct ..." (`handler: anytype`). The cited first unresolved call is `in.takeDelimiter` at `stdio.zig:21`, whose type `Reader` is an alias of `std.Io.Reader`, not a covered struct |

Each path matches the expectation frozen before the baseline. `handleLine`
also gains its caller `callServerTool` (`root.zig:3348`) as a fact; the
remaining mentions stay unresolved with their reasons.

### Edit History Against Fresh Processes

A second disposable driver, procedure: copy the root; start one long-lived
`semidx-mcp` process; at each step send `semidx_sync`, then for every card look
up both endpoints and send `semidx_call_path` as in the replay driver, and
render each result as one line (for `found`, every definition's path, start
line and name, and every step's call site, resolution, freshness and
producer; otherwise the outcome and the cited unresolved call's site,
designator, resolution and explanation). Then start a fresh process on the same
root, run the same cards, and compare the lines byte for byte. Ids and tokens
are looked up separately in each process.

| Step | Edit | `changed`/`analyzed`/`invalidated` | Long-lived vs fresh | Cards |
| --- | --- | --- | --- | --- |
| r0 | none | no change | identical | C1-C3 found, C4 `no_path` |
| r1 | `pub fn capture` in `sync.zig` made `fn capture` | 1 / 2 / 1 | identical | C1 `no_path`; others unchanged |
| r2 | restored | 1 / 2 / 1 | identical | C1 found again |
| r3 | `respond` gains a parameter `extra: u8` in `root.zig` | 1 / 1 / 0 | identical | C2 `no_path`; others unchanged |
| r4 | restored | 1 / 1 / 0 | identical | C2 found again |

The long-lived process exited 0. No step reanalyzed a unit beyond the edited
unit and, for the provider edit, its one importer.

### Measurements

Same driver and blocks as Stage 0, on the same copy.

| Measurement | Baseline (`f8b63fd`) | Now (`1bad47f`) |
| --- | --- | --- |
| Initial index, 15 runs (s) | 0.318-0.335, median 0.323 | 0.330-0.348, median 0.334 |
| Reanalysis counts, steps A, B, C | as in Stage 0 | identical in all three blocks |
| Current assertions on the copy (full `semidx_health`) | 8,801 fact, 11,597 unresolved | 9,464 fact, 10,934 unresolved |
| Diagnostics on the copy | 3 failed, 279 unsupported, 2 confirmed absence | identical |

The 663 assertions that moved from unresolved to fact are the whole change in
assertion counts.

### Final Review

Reviewed `1bad47f` (Stages 1–2), `8d71cc6` (Stage 3 evidence), and ADR 031
against the frozen `f8b63fd` cases. Acceptance is **blocked** on F2 and F3.
Completed review fix cycles: **0**. The plan remains in progress.

#### Confirmed Findings

- **F2 (P1, open).** The new call rules count source spellings as Zig names.
  A struct containing both `pub fn f(_: S) void {}` and
  `pub fn @"f"(_: S) void {}` still appears to declare one `f` under
  [container scope collection](../../src/frontends/zig.zig#L682) and the
  [callability check](../../src/frontends/zig.zig#L728). Zig 0.17.1 rejects
  the duplicate. The ReleaseSafe server emits a current Rule 1 fact for a
  same-file `S.f()` with equivalent duplicate declarations. It also emits
  current Rule 2 and Rule 3 facts for `lib.S.f(p)` and `p.f()` with
  `p: lib.S` after the equivalent duplicate is added to the imported provider.
  The scan invalidates the importer once and the fresh process returns the
  same false facts. A nested `const @"S"` colliding with a top-level `S`
  likewise yields a Rule 3 fact where Zig reports an ambiguous receiver type.
  Compare Zig identifier meanings for lexical checks and duplicate counts,
  or conservatively decline a proof when a quoted spelling could collide.
  Cover the three rules and preserve a neighboring unique-name positive case.
- **F3 (P2, open).** [Registration of missing-path reads](../../src/frontends/zig_imports.zig#L66)
  appends a reader to the forward list before allocating its reverse entry.
  A standalone `zig test` with `std.testing.FailingAllocator` at allocation
  index 4 returns `OutOfMemory` from the reverse append. `forget` leaves one
  reader registered for `x.zig`, and a successful retry skips the reverse
  append because the forward reader is already there. The next `forget`
  still leaves one reader. Failure at index 3 leaves an empty owned key.
  A retained live reader can be reanalyzed when an old path appears even
  after it has stopped importing that path. The MCP recovery lane rebuilds
  after a failed reconcile. Make replacement preserve both directions on
  failure and prove cleanup after a retry with an allocation-injection test.
- **F1 (P2, open, pre-existing).** The default-budget `semidx-dev` file-argument
  path independently confirmed the cross-unit effect. A valid `b.zig` is
  current when indexed alone. After a cancelled Zig parse of an 8,454,350-byte
  file, `b.zig` loses its definition and is left pending with `analysis_failed`.
  This is a second manifestation of the original false `confirmed_absence`
  probe. The missing reset in [the parser adapter](../../src/frontend/tree_sitter.zig#L107)
  predates this plan. The default MCP repository scan omits files at or above
  [4 MiB](../../src/source/scan.zig#L46), so the direct file-argument path was
  used to reach the 8 MiB parse budget. The disposition remains open outside
  Plan 038.

#### Independent Checks

- `./scripts/check-zig-version.sh` matched Zig 0.17.1. The ReleaseSafe install,
  `zig build test --summary all`, `zig build test-mcp --summary all`,
  `zig build preview-gate`, and `zig fmt --check build.zig src tests` exited 0.
  The repository-copy recovery profile exercised 32 allocation failure points
  and 29 rebuilds in each failure mode. Plan and register checks found no drift.
- Replayed C1–C4 through the ReleaseSafe binary on `git archive f8b63fd`.
  All five states matched fresh processes on source locations, targets,
  resolution, and provenance after discarding process-specific ids and
  snapshot fields. Invalidations were 1 for each provider edit and 0 for each
  same-file signature edit. A separate absent-import retarget probe woke no
  reader when the abandoned path appeared and exactly one when the provider
  moved to the new path. The final result agreed with a fresh process.
- Closed the unavailable-parser verification gap with a disposable
  ReleaseSafe build. A copied generated Zig grammar advertised ABI 255, so
  the real tree-sitter runtime rejected it while the other six parsers remained
  available. A provider and importer exercising all three new call forms
  were pending with two `analysis_unavailable` diagnostics and no Zig
  definitions. Each stdio probe exited 0. Stage 3 timing figures were reviewed
  from the recorded runs.

#### Review Quality Rubric

| Implementation criterion | Score | Evidence |
| --- | ---: | --- |
| Semantic correctness | 0 | F2 demonstrates current false facts from all three new rules despite correct positive controls. |
| Supported coverage | 2 | The vertical-slice rule matrix and independent C1–C4 replay cover same-file, imported, typed-receiver, and `anytype` boundary behavior. The isolated ABI check covers unavailable Zig analysis. |
| Incremental equivalence | 2 | All five replay states agree with fresh processes, including disappearance and restoration. The exact-path retarget probe agrees with a fresh process after the move. |
| Failure handling | 1 | The MCP recovery gate passes and a rejected grammar gives honest unavailability. F3 demonstrates inconsistent reader ownership after allocation failure in the frontend. |

Fix quality is not applicable to the initial review. Rerun the focused F2 and
F3 probes and the affected regression lanes after fixes. The closure updates
remain pending acceptance.

### Review Fix Cycle 1, 2026-12-06

Fixes for F2 and F3 on top of `9604500`. F1 stays open outside the plan and
was not touched.

#### F2: Names Compare As Zig Reads Them

Root cause: every name the frontend collected or compared was the source
spelling, so `f` and `@"f"` counted as two names although Zig 0.17.1 reads
them as one. Uniqueness, absence, and lookup checks in all three rules could
therefore prove a uniqueness the compiler denies.

Fix, in [`src/frontends/zig.zig`](../../src/frontends/zig.zig):

- `identifierName` reads an identifier as Zig does: `@"..."` is decoded with
  the standard library's string-literal parser, any other spelling is itself.
  A quoted identifier that does not decode, or decodes to nothing, has no
  known name.
- Every name collected for a check (top-level names and declared names,
  container names and declarations, members, parameters, body bindings,
  import aliases, written receiver types) and every name read from a callee is
  compared in that form. Identity still uses the written spelling, so no
  entity's identity changes.
- A name with no known name collides with every other in uniqueness and
  absence checks, so such a scope proves nothing; a callee or receiver type
  written with one is refused with its own explanation.
- The provider side ([`src/frontends/root.zig`](../../src/frontends/root.zig))
  decodes exported container and member names the same way when it reads
  them from the graph, and leaves out a name that does not decode.

The ADR 006 bare and relative-import rules share the collected names, so the
same correction applies to them: a `fn f` beside a `fn @"f"` is no longer a
unique target or export there either.

Tests in [the vertical slice tests](../../tests/vertical_slice_test.zig):

- "zig names compare as Zig reads them, so a quoted duplicate leaves the call
  unresolved under every rule": with the provider declaring `f` once, Rule 2
  and Rule 3 resolve `lib.S.f(p)` and `p.f()`; adding `pub fn @"f"` withdraws
  both after one importer invalidation, and a fresh index agrees. Rule 1
  refuses `Local.f()` beside `fn @"f"`; a nested `const @"R"` makes a receiver
  typed `R` ambiguous; unique names resolve however they are written
  (`@"h"` called as `h`, `g` called as `@"g"`, a receiver typed `@"R"`), and
  the importer has exactly the 6 expected facts.
- "a quoted identifier whose string literal does not decode collides with
  every name".

#### F3: Path Reads Recorded In Both Directions Or Neither

Root cause: `Imports.replace` appended the importer to a path's reader list
and then allocated its reverse entry; a failure between the two left a
reader that `forget` could not find, and a retry skipped the reverse entry
because the reader was already listed. A failure after creating a key left
it empty.

Fix, in [`src/frontends/zig_imports.zig`](../../src/frontends/zig_imports.zig):
`replace` reserves one reverse slot per path before recording any, and each
read allocates its key and its reader slot before either list changes; a key
it created is taken back if the reader slot cannot be allocated. Both appends
then cannot fail.

Test: "a replace interrupted by an allocation failure stays consistent, and a
retry and forget leave nothing behind" injects a failure at every allocation
and every resize index of two overlapping `replace` calls with
`std.testing.FailingAllocator`, checks that both directions agree and that no
key is empty, retries with failures off, and checks that forgetting both
importers empties both maps.

#### Before And After

| Finding | Before the fix | After the fix |
| --- | --- | --- |
| F2 | With `src/frontends/zig.zig` and `src/frontends/root.zig` from `9604500` and the new tests, both F2 tests fail: the duplicate test at its check that `imported -> S.f` is gone after `pub fn @"f"` is added (the false fact is still current), and the undecodable test at its check that `call` has no fact | Both pass |
| F3 | With the `9604500` `replace`, the F3 test fails at its consistency check (an empty key after an injected failure) | Passes |

#### Verification

| Command | Result |
| --- | --- |
| `./scripts/check-zig-version.sh` | Zig 0.17.1 matches the pin |
| `zig fmt --check build.zig src tests` | clean |
| `zig build test-core --summary all` | 6/6 steps succeeded |
| `zig build test-core -Dgrammars-dir=/nonexistent --summary all` | 6/6 steps succeeded |
| `zig build test --summary all` | 26/26 steps succeeded; 413 of 414 tests passed, 1 skipped (as before) |
| `zig build test-mcp --summary all` | 15/15 steps succeeded |
| `zig build preview-gate` | exit 0; 48 `gate: hard pass`, no `gate: FAIL`; recovery profile 32 failure points, 29 rebuilds in each mode |
| ReleaseSafe build of the fix, Stage 3 replay driver on the `f8b63fd` copy | C1-C3 `found` and C4 `no_path`, unchanged; exit 0 |
| ReleaseSafe build of the fix, Stage 3 edit-history driver | all five steps identical to fresh processes, and line for line identical to the pre-fix history |
| Full `semidx_health` on the copy | 9,464 fact and 10,934 unresolved assertions, diagnostics unchanged |

Fix cycle 1 is complete and awaits the follow-up review. F1 remains open
outside Plan 038.

## Follow-Up Review And Closure, 2026-12-20

Reviewed revision: the fixes of `7a992f5`, and the Zig frontend as it stands at
`0cfa879`, where Plan 039 had changed shared code around it. This review did
not write the fixes.

| Finding | Before | After | Outcome |
| --- | --- | --- | --- |
| F2 | With `zig.zig` and `root.zig` from `9604500` under the `7a992f5` tests, both quoted-name tests fail | The three rules leave `f` beside `@"f"` unresolved, same-file and imported, and a nested `@"S"` makes the receiver type ambiguous. Zig 0.17.1 rejects both duplicates (`duplicate struct member name 'f'`). The neighboring unique `g`, also written `@"g"`, stays a fact | fixed |
| F3 | With the `9604500` `replace` under the `7a992f5` test, the allocation-failure test fails | It passes | fixed |
| F1 | Not re-examined | Not changed | open outside this plan. The MCP scan omits files at or above 4 MiB, so the installed server does not reach the 8 MiB parse budget |

Further checks on the ReleaseSafe stdio binary:

- C1 to C3 `found` with the frozen call sites and C4 `no_path` on the `f8b63fd`
  copy, and all five edit-history steps equal a fresh process.
- Randomized parity: rewrite or delete one or two of five small Zig units
  (visibility, quoted names, receiver shapes, `usingnamespace`, absent imports,
  syntax errors), sync, and compare every outgoing relationship with a fresh
  process. Three seeds of 60 steps, 1,036 call facts compared, no mismatch.
- The lanes on this code are recorded in the
  [Plan 039 review](039_minimal_typescript_frontend_progress.md#verification-2).

| Criterion | Score | Evidence |
| --- | ---: | --- |
| Semantic correctness | 2 | F2 probes with the compiler as oracle, and the frozen cards |
| Supported coverage | 2 | C1 to C3, and unique names under all three rules |
| Incremental equivalence | 2 | Edit history and randomized parity |
| Failure handling | 2 | F3 allocation-failure test |
| Fix: root cause, before and after, counterexample, positive control | 2 each | Table above |

Decision: **accepted** after one completed fix cycle.

Closure: the capability matrix, MCP reference, README score, `MEMORY.md`,
Follow-up 006, the backlog, and the roadmap state the implemented subset. The
recomputed score is 7/10, the plan's target: definitions 2, same-file 2 (bare,
struct-qualified, and receiver calls), cross-file 2 (alias, imported struct, and
imported receiver type, with value arguments), target selection 1 (receiver type
and argument count), project context 0.
