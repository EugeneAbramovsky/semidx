---
title: "Zig container and typed receiver calls progress"
doc_type: "progress_log"
lifecycle: "active"
status: "in_progress"
agent_action: "reference_for_context"
updated: "2026-12-06"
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

Status: **submitted, awaiting acceptance of
[ADR 031](../adr/031_resolve_zig_container_qualified_and_typed_receiver_calls.md)**.
Stage 1 starts only after the operator accepts it.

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

### Next Step

After ADR 031 is accepted: Stage 1, Rules 1, 2 and 4 with MCP discovery,
following the plan. Compare against the baseline tables above.
