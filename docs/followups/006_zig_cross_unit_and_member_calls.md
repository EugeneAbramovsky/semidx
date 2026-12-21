---
title: "Zig cross-unit and member call resolution"
doc_type: "follow_up"
lifecycle: "active"
status: "open"
agent_action: "use_as_input_for_future_plan_only"
updated: "2026-12-20"
---

# Zig Cross-Unit And Member Call Resolution

## Classification

`coverage_gap`

## Source

Found in the Plan 004 Stage 4 dogfood run over this repository and recorded as
residual risk.

See
[Plan 004 Stage 4 residual risk](../reports/004_zig_frontend_and_mcp_preview_progress.md#residual-risk)
and [ADR 005](../adr/005_add_zig_frontend_and_local_mcp_preview.md).
[ADR 006](../adr/006_allow_narrow_zig_member_definitions_and_local_import_calls.md)
now admits the narrow member-definition and local-import call rules that a future
implementation plan may apply.

## Progress Notes

- **2026-09-17, [Plan 006](../plans/006_zig_dogfood_semantic_coverage.md)**
  resolved part of this scope under ADR 006: direct member functions of
  top-level containers are definitions, their bodies are analyzed, and
  `alias.foo(...)` through a top-level `@import` of a relative path is a
  cross-unit `CALLS` fact to the one exported `pub fn` of that name, with a
  provider dependency ([evidence](../reports/006_zig_dogfood_semantic_coverage_progress.md)).
  Still open: calls through receivers and values (`self.index.publish()`),
  nested namespaces (`alias.Container.foo()`), container-member targets,
  package imports, and the missing-provider-file false negative. The section
  below records the behavior found in Plan 004.
- **2026-12-06, [Plan 038](../plans/038_zig_container_and_typed_receiver_calls.md)
  Stage 0** found a further false negative in the implemented ADR 006 rules.
  Inside a member function, a bare name or an alias qualifier that a field of
  the enclosing container shares stays unresolved ("the enclosing container
  declares a member of this name"), because the frontend counts fields among
  the container's names. Fields are not in Zig's lexical scope, so the name
  still means the top-level declaration (probe p08 in the
  [Plan 038 evidence](../reports/038_zig_container_and_typed_receiver_calls_evidence/README.md)).
  No false fact results. [ADR 031](../adr/031_resolve_zig_container_qualified_and_typed_receiver_calls.md)
  counts only declarations for its own rules; the ADR 006 rules are left
  unchanged by Plan 038.
- **2026-12-20, Plan 038 closed.** Container-qualified calls, typed-receiver
  calls, and the missing-provider-file false negative are resolved under
  ADR 031. Still open: receivers through fields, locals, and value chains,
  enum, union, opaque and nested owners, `@This()` aliases, `anytype`, package
  imports, and the shared field name above.

## Behavior Found In Plan 004

The Zig frontend resolved only a bare call to the unit's one top-level function
of that name. Everything else stayed honest but incomplete:

- Declarations inside containers, such as `Server.handleLine`, are not
  definitions, and their bodies are not walked, so calls made inside methods
  are not recorded.
- Calls through a namespace or a value, such as `protocol.writeString(...)` or
  `self.index.publish()`, are recorded as unresolved `CALLS` with the callee
  text as designator.
- `@import` bindings are not resolved to source units.

As a result `semidx_references` lists only same-unit callers of a Zig function.
In the dogfood run, `semidx_references` for `writeString` in
`src/mcp/protocol.zig` listed its three same-unit callers. Its many calls from
`src/mcp/tools.zig` and `src/mcp/root.zig` are written `protocol.writeString(...)`,
a field-expression callee, and by the frontend's rule are recorded only as
unresolved designators, so none of them was listed.

No false fact is produced: the gap is visible through resolution and
unsupported-construct diagnostics.

## Why Deferred

Plan 005 (preview release readiness) excludes widening language semantics. The
current behavior preserves the fact/unresolved distinction, so it does not
block `v0.1.0-preview.1` as long as the capability matrix and release notes
state it.

Prioritize implementation by dogfood pain after the preview release.

## Acceptance Direction

- Cross-unit Zig resolution is outside ADR 005, which admits only same-unit
  calls. ADR 006 now supplies the decision record for the narrow local-import
  subset; the implementation and verification work remains open.
- ADR 003 forbids repository-wide name matching as graph assertions: a call
  may become a fact only through language-correct resolution, such as an
  `@import` of a relative path resolved exactly from the importing unit's
  directory to a known unit followed by a public top-level declaration of that
  unit, never by matching the callee's last name segment.
- Container members as definitions and method-call resolution are separate
  steps from cross-unit function calls; each should be scoped explicitly.
- Follow Plan 003's precedent where possible: language vocabulary in extension
  payloads and analyzer projections, without admitting `module` or `IMPORTS`
  unless `CORE.md` admission is completed first.
- Record analysis dependencies on provider units as soon as a local import alias
  is established, even if the specific call remains unresolved, so provider
  additions, removals, and renames invalidate dependents.

## Required Tests

- `const p = @import("protocol.zig"); p.writeString()` resolves to the one
  public top-level function in that unit, with a dependency on it.
- `@import("../outside.zig")` escaping the root, a case-mismatched path, a
  missing unit, and duplicate provider candidates do not establish an alias.
- A non-`pub` target, a missing unit, a package import such as
  `@import("std")`, a shadowed binding, and a computed callee stay unresolved
  with explanations.
- An edit that adds, removes, or renames the provider's declaration invalidates
  the dependent and updates the call rather than leaving stale current results.
- If container members become definitions: identity evidence carries the
  container path, a body edit preserves identity, and calls inside members are
  recorded under the same narrow rules.
- `semidx_references` counts a resolved call once and still lists no
  unresolved designator as a caller.
