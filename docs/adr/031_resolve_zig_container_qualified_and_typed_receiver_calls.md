---
title: "Resolve Zig container-qualified and typed receiver calls"
doc_type: "adr"
lifecycle: "active"
status: "accepted"
agent_action: "reference_for_context"
updated: "2026-12-06"
---

# 031: Resolve Zig Container-Qualified And Typed Receiver Calls

## Context

[ADR 006](006_allow_narrow_zig_member_definitions_and_local_import_calls.md)
admits direct `fn` members of top-level containers as definitions and resolves
two call forms: a bare name to the unit's one top-level function, and
`alias.f(...)` through a relative `@import` alias to the provider's one
exported top-level `pub fn`. It leaves `alias.Container.f()`, receiver calls
such as `self.f()`, and container-member targets unresolved.

[Plan 038](../plans/038_zig_container_and_typed_receiver_calls.md) Stage 0
replayed three real impact questions about this repository and found the first
missing edge of each in exactly those forms: `sync.PublishedRoots.capture(...)`
from `Server.init`, `self.respond(...)` with `self: *Server`, and
`server.handleLine(...)` with `server: *Server`
([progress log](../reports/038_zig_container_and_typed_receiver_calls_progress.md#stage-0-freeze-the-cases-and-approve-the-rules)).
The same stage ran compiler probes on the pinned Zig 0.17.1 and read the shapes
of the pinned tree-sitter grammar
([evidence](../reports/038_zig_container_and_typed_receiver_calls_evidence/README.md)).
Probe names below refer to that evidence.

[Follow-up 006](../followups/006_zig_cross_unit_and_member_calls.md) records
the gap, including the missing-provider-file false negative this decision
also closes for repository scans.

## Decision

This record extends ADR 006. Every ADR 006 rule, check, and refusal stays as it
is. It adds three call rules and one provider-read rule to the default Zig
frontend. They apply wherever the Zig parser is available and need no option.

### Shared Lexical Checks

A call is decided inside the body of a covered function, top-level or member,
as today. A name `N` written in that body or in that function's parameter list
**denotes the top-level declaration `N`** only when all of the following hold:

- no parameter or body binding of the function is named `N` (the existing
  binding collection, scope ignored);
- for a member function, the enclosing container has no `usingnamespace` and
  declares no `fn`, `const`, or `var` named `N`. Its fields do not count: a
  field is reached only through a value, so it neither hides nor collides with
  a name (Probe p08). When the container does declare `N`, the unresolved
  explanation says which case applies: the top level declares `N` too, which
  Zig rejects as an ambiguous reference (Probe p07), or only the container
  does, so `N` names a nested declaration outside these rules (Probe p09);
- the unit has no `usingnamespace`; and
- the unit's top level declares `N` exactly once.

A **covered struct** is a top-level `const` bound directly to a `struct`
expression, which ADR 006 already records as a `container` definition with
label `zig.container = struct`. Enum, union, and opaque containers are not
owners under this decision.

A **direct callable member `f` of struct `C`** exists only when `C`'s direct
members (fields, `fn` declarations, and `const`/`var` declarations) declare the
name `f` exactly once, and that one declaration is a named `fn` with a body,
which ADR 006 records as a member `function` definition. A field of that name
(Probe p05), a declaration alias such as `const f = other;` (Probe n14), and a
duplicate (Probe n05) leave no member.

This record owns the Zig-specific terms it defines in bold: *denotes the
top-level declaration*, *covered struct*, *direct callable member*, and
*receiver slot*.

### Rule 1: Same-File Container-Qualified Call

A callee `field_expression(object: identifier C, member: identifier f)` is a
`CALLS` fact to the member definition `C.f` of the analyzed unit when `C`
denotes the top-level declaration `C` under the shared checks, `C` is a covered
struct, and `f` is a direct callable member of `C`. Any visibility is accepted
within the file (Probe p01). Arguments are not inspected: Zig has no
overloading, and a wrong argument count is a compile error, not another target
(Probe n09).

### Rule 2: Imported Container-Qualified Call

A callee `field_expression(object: field_expression(identifier alias,
identifier C), member: identifier f)` is a `CALLS` fact to the provider's
member definition `C.f` when:

- `alias` is established under ADR 006, including its existing lexical checks,
  and its provider unit is current;
- the provider has a current container definition `C` labelled
  `zig.export = container`; the provider labels a covered struct so only when it
  is written `pub const C = struct ...` and the provider's top level declares
  `C` exactly once, in a unit without `usingnamespace` (Probe n02); and
- the provider has a current member definition with `container_path = [C]` and
  name `f` labelled `zig.export = callable`; the provider labels a member so
  only when `C` is exported as above, the member is written `pub fn`, and it is
  a direct callable member of `C` (Probes n01, p02).

The fact carries the provider dependency the alias already declares.

### Rule 3: Explicitly Typed Receiver Call

A callee `field_expression(object: identifier p, member: identifier f)` is a
`CALLS` fact to the member definition `T.f` when all of the following hold.

The receiver:

- `p` is a parameter of the enclosing covered function, written `p: <type>`
  with no `comptime` or other modifier, and `p` is bound exactly once in that
  function, by the parameter itself (Probes n15, n16);
- neither the unit's top level nor the enclosing container, if any, declares
  a `fn`, `const`, or `var` named `p`; a field named `p` does not count
  (Probe p10); and
- `<type>` has one of the shapes below. A pointer shape is a `pointer_type`
  whose anonymous tokens are exactly `*` or `*` `const`. Every other shape,
  including `[*]T`, `[]T`, `?*T`, `*volatile T`, `*align(n) T`, `*allowzero T`,
  `*const *const T`, `anytype`, a call, and a longer path, leaves the call
  unresolved (Probes n11, n12, p06).

| Written type | Parsed shape | Receiver kind | Owner |
| --- | --- | --- | --- |
| `T` | `identifier` | value | same file |
| `*T` | `pointer_type("*", identifier)` | pointer | same file |
| `*const T` | `pointer_type("*", "const", identifier)` | const pointer | same file |
| `alias.T` | `field_expression(identifier, identifier)` | value | imported |
| `*alias.T` | `field_expression(pointer_type("*", identifier), identifier)` | pointer | imported |
| `*const alias.T` | `field_expression(pointer_type("*", "const", identifier), identifier)` | const pointer | imported |

The pinned grammar binds `*` before `.` in the last two rows. Zig reads them as
pointers to `alias.T`, and the frontend reads those exact shapes that way and
no other.

The owner:

- same file: `T` denotes the top-level declaration `T` under the shared
  checks, evaluated in the enclosing function, and `T` is a covered struct;
- imported: `alias` is established and current under ADR 006, and the provider
  has a current container definition `T` labelled `zig.export = container`
  (Probe p04).

The target:

- `f` is a direct callable member of `T`; for an imported owner, the member is
  labelled `zig.export = callable` (Probe n13);
- the member's first parameter is its **receiver slot**, written `name: T`,
  `name: *T`, or `name: *const T` under the same shape and modifier rules, with
  `T` the owner's own name as a bare identifier. A slot written through an alias
  such as `Self = @This()`, `anytype`, or any other type leaves the call
  unresolved (Probes p06, n10);
- the receiver kind fits the slot, as Zig 0.17.1 accepts them (Probes p03,
  n06, n07):

  | Receiver kind | `T` slot | `*T` slot | `*const T` slot |
  | --- | --- | --- | --- |
  | value | fits | refused | fits |
  | pointer | fits | fits | fits |
  | const pointer | fits | refused | fits |

- the call has exactly one argument fewer than the member has parameters, and
  the member has no variadic parameter (Probe n08).

`self.f(...)` inside a member of `T` with `self: *T` is this rule; it has no
separate form. The fact targets the declared member function, never a field.

To read an imported member without its source, the provider's frontend records
two further labels on every member `function` definition it labels
`zig.export = callable`: `zig.parameters`, the decimal parameter count, absent
when the list is variadic; and `zig.receiver`, `value`, `pointer`, or
`const_pointer`, absent when the first parameter is not a receiver slot as
defined above. A same-file owner is read from the analyzed syntax under the same
definitions. These labels are Zig extension vocabulary and are not part of
identity.

### Rule 4: Provider Reads And Invalidation

- **Present provider.** Rules 2 and 3 read only current provider facts and
  labels, through an alias that already declares its provider dependency
  (ADR 006). A provider reanalysis therefore reanalyzes the importer, so a
  provider-side signature, visibility, owner, or member change reaches the
  importer's facts. Same-file rules read no other unit.
- **Absent provider.** When a top-level import names a root-relative `.zig`
  path under the root and no live Zig unit has that path, the importer records
  a reader hint keyed by that exact normalized path. Every live Zig unit
  exposes one aspect under its own exact path. Repository-scan upkeep compares
  aspects before and after each change, so a unit added at, moved into, or
  removed from that path reanalyzes the hinted importers. A unit added at any
  other path matches no key and wakes nobody. The importer's hints are
  replaced each time it is analyzed and dropped when it is removed. Lookup is
  by exact key, never by scanning readers. This applies to ADR 006
  `alias.f(...)` calls and to Rules 2 and 3 alike.
- Units added one at a time outside a repository scan are not covered by this
  rule and keep the documented order dependence.

**Amendment, 2026-12-06 (Plan 038 Stage 1).** The last bullet was too narrow.
`Index.addUnit`, `Index.removeUnit`, and `Index.renameUnit` run the same upkeep
as a repository scan, so the rule covers them as well: an importer added
before its provider is reanalyzed when the provider is added. The test
"a zig importer added one unit at a time before its provider finds it when
the provider is added" in the [vertical slice tests](../../tests/vertical_slice_test.zig)
shows it. A unit analyzed without a graph still reads no path.

### Discovery And Evidence

The Zig `coverage_note` in full `semidx_health` names all four call rules,
bare, relative-import, container-qualified, and typed-receiver, with their
written forms and limits, before any symbol is queried. Each fact's
`resolution.method` names the rule that produced it. An unresolved call keeps
an explanation naming the first check that failed. When the Zig parser is
unavailable, the existing `analysis_unavailable` path applies and no rule runs.

### Refusals

Every case outside the rules stays an unresolved `CALLS` with an explanation,
or keeps its existing unsupported-construct diagnostic: value fields and
chains such as `self.index.publish()`; locals and inferred receiver types;
receivers typed through an alias, `@This()`, `anytype`, an optional, a slice,
a many-item or qualified pointer, or a call; nested containers; enum, union, and
opaque owners; non-`pub` imported owners or members; package and named imports
such as `@import("std")` or `@import("semidx")`; computed callees; and generic
or comptime-dependent target selection.

## Rationale

The rules follow Zig's own lookup. A container name in a function body
denotes one declaration, because Zig rejects locals and parameters that shadow
a declaration (Probes n03, n04) and rejects a container declaration that
collides with an outer one in use (Probe p07). Fields are not in lexical scope,
so a field named like a type or a parameter changes neither (Probes p08, p10).
A struct cannot hold a field and a declaration of one name (Probe n05), so a
name declared once as a `fn` is the member `x.f` selects. A non-`pub` declaration is invisible from another file
(Probes n01, n02, n13). A receiver call passes the receiver as the first
argument and adjusts only between a value and a single pointer level, refusing
to drop `const` (Probes p03, n06, n07, n11, n12). The frontend refuses wherever
it cannot see one of these conditions, so a refusal can be wrong only by
leaving a call unresolved.

Zig analyzes a function body only when it is referenced (Probe n17). As with
ADR 006, a fact states which declaration a call designates where the body is
analyzed. It does not claim that the program compiles.

The absent-provider hint closes a false negative ADR 006 left open. It uses
the existing reader-hint channel rather than a dependency, because an absent
unit has no identity to depend on, and it keys the hint by the exact path the
import names, so the cost of a scan grows with real readers, not with the
number of files added.

## Consequences

- Plan 038 Stage 1 implements Rules 1, 2 and 4 and their discovery; Stage 2
  implements Rule 3. Neither needs a further decision inside these rules.
- Member definitions gain the labels `zig.export`, `zig.parameters`, and
  `zig.receiver`, and covered structs gain `zig.export = container`, under the
  conditions above. Identity is unchanged: a body or signature edit keeps the
  member's identity where correspondence is established and refreshes its
  labels.
- An importer is reanalyzed when a file appears at, moves into, or leaves a
  path it imports, during repository scans.
- No shared-core kind, `module`, `IMPORTS`, public tool argument, schema field,
  or runtime compiler dependency is added. The Zig compiler is a verification
  oracle only.
- The [capability matrix](../spec/capability_matrix.md#zig), MCP reference,
  `MEMORY.md`, and Follow-up 006 must state the implemented subset at Plan 038
  closure.

## Constitutional Decision Test

| Constitution §11 question | Decision |
| --- | --- |
| Graph authority | The Zig frontend emits each fact from parsed syntax, the analyzed unit's own declarations, and current provider facts and labels. No name match across the repository decides a target ([ADR 003](003_reject_name_match_assertions.md)). |
| Entity nodes | Targets are the existing member `function` definitions. Aliases, receivers, and hints are analysis context, not entities. |
| Knowledge categories | A call is a fact only when every check holds; otherwise it stays unresolved with the failed check as its explanation. No approximate assertion is created. |
| Identity | Member identity stays scope, language, role, name, and container path. The new labels are extension data refreshed in place. |
| Incrementality | Present providers use the ADR 006 dependency; absent providers use exact-path reader hints in repository-scan upkeep. Queries still observe one published snapshot. |
| Language meaning | Containers, visibility, receiver slots, and their labels stay Zig extension vocabulary. `CALLS` keeps its core meaning. |
| Consumer independence | Discovery and evidence report the rules; MCP does not choose targets. |
| Local operation | Analysis reads local source and graph state. The pinned compiler is used only for verification probes. |

## Verification Evidence And Planned Checks

Stage 0 evidence: the probes in the
[evidence file](../reports/038_zig_container_and_typed_receiver_calls_evidence/README.md),
each mapped to a rule above, and the baseline replay in the progress log.

| Rule | Positive probe | Neighboring negative probes |
| --- | --- | --- |
| Shared checks | p01, p03, p08, p10 | p07, p09, n03, n04, n15, n16 |
| Direct callable member | p01, p02 | p05, n05, n14 |
| 1 Same-file container | p01, p08 | p07, p09, n03, n05, n14 |
| 2 Imported container | p02 | n01, n02 |
| 3 Typed receiver | p03, p04, p10 | p06, n06, n07, n08, n10, n11, n12, n13 |

Plan 038 must add fixtures in the
[vertical slice tests](../../tests/vertical_slice_test.zig) for each row,
repository edit-history tests for the absent-provider path (add, remove,
restore, and move into the exact path with the importer unchanged, and an
unrelated path that wakes nobody), provider-side signature, visibility, and
owner changes, body-only edits that preserve member identity, and a stdio
replay of the frozen cards compared with a fresh process at every step.
