---
title: "Resolve TypeScript same-class private this.method calls"
doc_type: "adr"
lifecycle: "accepted"
status: "accepted"
agent_action: "reference_for_context"
updated: "2026-12-26"
---

# 034: Resolve TypeScript Same-Class Private `this.method` Calls

## Feature Or Dependency

[ADR 032](032_add_minimal_typescript_frontend.md) covers TypeScript definitions,
same-unit bare value calls, simple type references, and explicit relative
ES-import calls, while leaving every receiver call (`this.m()`, `obj.m()`,
`super.m()`) unresolved.

In real TypeScript modules — including the frozen `AISymphony` pilot at
`7bbe3b7` ([Plan 043](../plans/043_focused_impact_queries_and_typescript_receiver_calls.md)),
where `Backend.request` calls `this.start()` on the fallback branch in
`vscode/src/extension.ts` — a stateful class encapsulates lifecycle helpers as
`private` instance methods and calls them through `this.name(...)` from sibling
instance methods of the same class. Leaving every `this.name(...)` call
unresolved breaks intra-class impact paths even when both methods sit side by
side in one covered class with no inheritance, decoration, or member mutation.

At the same time, general JavaScript/TypeScript receiver dispatch (`obj.m()`,
public/protected `this.m()` overridable by subclasses, decorated classes or
members, explicit `this` parameters, rebound `this` inside nested `function` or
object-literal methods, and mutable field properties such as constructor
parameter properties `private cb: () => void`) cannot be established from
single-class syntax alone.

This record extends [ADR 032](032_add_minimal_typescript_frontend.md) with one
narrow `CALLS` fact rule (Rule 5) in `frontend.typescript`, verified against
`tsc 5.9.3`, `Bun 1.5.0`, and `tree-sitter-typescript` `v0.23.2` (`f975a62`) in
[the Plan 043 Stage 0 baseline](../reports/043_focused_impact_queries_and_typescript_receiver_calls_progress.md#stage-0-freeze-the-baseline-and-rule).

## Decision

The operator accepted this decision on 2026-12-26 in recorded message #49721.

### Rule 5: Same-Class Private `this.name(...)` Instance Method Calls

Inside a covered ordinary instance `method_definition` `M` of a covered
top-level `class` declaration `C`, a call expression `this.name(...)` is a
`CALLS` fact from `M` to target `definition` `T` (with resolution method
`"same-class private instance method call through lexical this"`) when **all**
of the following hold:

1. **Eligible enclosing class `C`:**
   - `C` is a uniquely named, non-`abstract`, undecorated top-level `class`
     declaration (`class_declaration`) in the unit, and the unit contains no
     assignment to `C`'s identifier.
   - `C` has **no `extends` superclass clause** (`extends_clause` absent).
     Type-only `implements` (`implements_clause`) is permitted.
   - `C`'s body contains **no computed member name** (`computed_property_name`
     on any method, field, or accessor) and **no `static` initialization block**
     (`class_static_block`), either of which could define or overwrite arbitrary
     member names dynamically.
2. **Eligible caller method `M` and lexical `this` scope:**
   - `M` is a covered ordinary non-`static`, undecorated `method_definition` of
     `C` (plain `property_identifier`, not `constructor`, `get`/`set`, `#name`,
     or computed).
   - `M` declares **no explicit `this` parameter** (a parameter whose pattern or
     name is `this`, which in TypeScript permits `.call(otherReceiver)` under
     `tsc`; Probe `N7`).
   - The call site lies within `M`'s **local lexical `this` scope**: directly in
     `M`'s body or parameter defaults, or inside nested block/control-flow
     statements or nested `arrow_function`s (provided no enclosing arrow carries
     an explicit `this` parameter), and **not** inside any nested construct that
     introduces an independent `this` binding (`function_expression`,
     `function_declaration`, `generator_function`,
     `generator_function_declaration`, nested `class` / `class_declaration`, or
     any `method_definition` inside an `object` literal — Probes `N5`, `N6`),
     nor inside a scope tainted by `with` or direct `eval(...)`.
3. **Plain non-optional `this.name(...)` invocation syntax:**
   - The call is a standard `call_expression` (not `new` and not a tagged
     template) with no optional-chaining token (`?.`) on either the member
     access (`this?.name()`) or the call (`this.name?.()`; Probe `N10`).
   - Its `function` child is a `member_expression` without `?.` whose `object`
     is the `this` keyword node (unparenthesized or parenthesized `this`) and
     whose `property` is a plain `property_identifier` `name` (not
     `private_property_identifier` `#name` and not a subscript `this["name"]`).
4. **Unique ordinary `private` instance method target `T` on `C`:**
   - Among **all** members of `C`'s body (covered methods, bodyless overload
     `method_signature`s, `abstract_method_signature`s, `public_field_definition`
     fields, `get`/`set` accessors, and `constructor` parameter properties
     `private name: ...` / `public name: ...` / `protected name: ...` /
     `readonly name: ...` — Probe `N9`), the name `name` appears **only** on a
     single covered ordinary non-`static`, non-`abstract`, undecorated
     `method_definition` `T` (preceding same-name bodyless `method_signature`
     overloads that merge into `T` under ADR 032 are allowed only if every
     overload signature and `T` itself carry `accessibility_modifier`
     `private` and none is `static` or decorated).
   - `T` carries explicit TypeScript `accessibility_modifier` **`private`**, and
     declares no explicit `this` parameter.
   - Any competing or non-method member named `name` on `C` — including a field
     `private name = () => ...`, a constructor parameter property
     `private name: () => void`, a `get`/`set` accessor, a `static` method, a
     `public` / `protected` / default-public method, or a duplicate method
     definition — withholds the fact.
5. **No observed reassignment or mutation of `.name` in the unit:**
   - Nowhere in the source unit (including `constructor`, field initializers,
     methods, and top-level/nested code) is property `name` assigned, updated,
     or deleted through a member expression (`x.name = ...`, `x.name ||= ...`,
     `x.name++`, `delete x.name`), subscript literal (`x["name"] = ...`,
     `delete x["name"]`), destructuring target (`({ x: this.name } = ...)`),
     dynamic subscript write/delete on `this` or a direct same-method local
     alias (`const self = this; self[k] = ...`), or `Object.assign` /
     `Object.defineProperty` / `Object.defineProperties` / `Reflect.set` /
     `Reflect.defineProperty` / `Reflect.deleteProperty` (including
     optional-chained forms such as `Object?.assign`, `Object.assign?.`, and
     `Reflect?.set`) targeting `this`, a direct same-method local `this` alias
     (`const self = this`), or a `.prototype` object (Probe `N8`). Multi-hop
     alias chains (`const a = this; const b = a`) and arbitrary wrapper helpers
     (`mutate(this)`) remain outside static Rule 5 scope.

### Alignment With Shared-Core `CALLS`

[CORE.md](../../CORE.md#calls) defines `CALLS` as *"a reference that invokes the
referenced definition. Language-specific dispatch semantics remain in
extensions... The accepted meaning is invocation evidence, not complete dispatch
resolution"*, and [ADR 027](027_explain_impact_with_bounded_call_paths.md)
states that a producer's recorded target names the statically selected
declaration while runtime dispatch and external mutation require separate
evidence.

Under `tsc 5.9.3` (`strict: true`):

- a `private` member on `C` cannot be accessed or assigned outside `C`
  (`TS2341`, Probe `N3`);
- no subclass `Sub extends C` can declare either a `private` or `public` member
  named `name` (`TS2415`, Probes `N1`, `N2`), so even if another unit extends
  `C`, valid TypeScript cannot override `C`'s `private` method `T`;
- `C` has no `extends` superclass, so `this` inherits no prototype chain between
  `C.prototype` and `Object.prototype` (Wait: names on `Object.prototype` such
  as `toString` / `valueOf` — if `C` declares `private toString()`, `C.prototype`
  owns `toString` ahead of `Object.prototype`!).

Untyped JavaScript reflection, `as any` casts outside the unit, or unbound
method extraction (`const f = obj.request; f.call(fake)`) lie outside static
declaration selection in every language slice (matching Java [ADR 012](012_java_value_receiver_calls.md)
and Swift [ADR 022](022_swift_member_calls_within_swiftpm_targets.md)) and are
stated explicitly in the capability matrix.

### Refusals And Provenance

- Every `this.name(...)` or other receiver call that fails any check in Rule 5
  remains an `unresolved` `CALLS` assertion with structured designator
  `{name: "<property>", qualifier: null}` ([ADR 010](010_designator_is_a_structured_name.md))
  and a specific refusal explanation naming the failed condition (for example:
  superclass or decorated class, open class with computed member or static
  block, static or `this`-parameter caller, rebound `this` inside nested
  function or object literal, optional-chained receiver call, non-private or
  non-method target member, or observed member mutation).
- Extension label `typescript.accessibility = private | protected | public` may
  be recorded on covered methods when an explicit `accessibility_modifier` is
  written, keeping language-specific visibility in `typescript.*` extensions
  without changing entity identity (`unit, typescript, method, name, [Class]`).
- Because Rule 5 is strictly intra-unit and intra-class, editing `C` or any
  statement in the unit already reanalyzes that unit through normal single-unit
  reconciliation; no new cross-unit `Upkeep` aspect or provider dependency is
  needed.

## Rationale

- **Directly solves the observed TypeScript gap without overclaiming dispatch:**
  On `AISymphony` (`7bbe3b7`), `Backend.request` -> `this.start()` is a same-class
  `private` helper call on a base-less class implementing `vscode.Disposable`,
  while `this.backlogChanged()` in the same class is a constructor parameter
  property callback that must **not** resolve to a method. Requiring an ordinary
  `private` `method_definition` with no superclass, no decorators, lexical
  `this`, and no observed mutation separates the two cleanly.
- **TypeScript `private` prevents valid subclass override (`TS2415`):** Unlike
  `public` or `protected` methods — where an exported class can be subclassed in
  another module and `this.helper()` dispatches dynamically to an override —
  TypeScript forbids subclasses from declaring any member colliding with a base
  `private` member. Restricting the initial slice to `private` avoids false
  monomorphic assumptions on overridable methods ([Follow-up 029](../followups/029_potential_impact_through_dynamic_dispatch.md)).

## Constitutional Decision Test

| Constitution §11 question | Decision |
| --- | --- |
| 1. Semantic graph as source of truth | Facts come solely from `frontend.typescript` AST analysis of the enclosing class, lexical `this` scope, member modifiers, and unit-wide mutation checks. |
| 2. Nodes as entities, not chunks | Both endpoints are existing `method` `definition` entities under `C`; call sites remain `SourceEvidence` ranges. |
| 3. Exact, unresolved, and approximate stay distinct | Only calls satisfying all five Rule 5 conditions become `CALLS / fact`; public/protected `this.m()`, `super.m()`, field callbacks, optional chains, rebound `this`, and mutated members remain `unresolved` with explicit explanations; zero `approximate` assertions are emitted. |
| 4. Stable semantic identity | Method identity stays `(unit, typescript, method, name, [Class])`. Changing `private` to `public` preserves the method entity while downgrading `this.name()` from `fact` to `unresolved` on reanalysis. |
| 5. Incrementality and consistent observation | Rule 5 reads only the analyzed unit's own CST, so single-unit edits, method removals, visibility changes, and restores converge to a fresh index on `Index.applyScan` and `semidx_sync`. |
| 6. Language frontends preserve meaning | TypeScript accessibility and `this` scoping remain inside `frontend.typescript` and `typescript.*` labels; no shared-core kind is added or widened. |
| 7. Consumers do not define the model | `semidx_call_path`, `semidx_references`, `semidx_context`, and `semidx_impact` consume the resulting `CALLS` fact through existing snapshot APIs without TypeScript-specific consumer logic. |
| 8. Local operation without mandatory outbound data | Analysis uses the already-pinned local `tree-sitter-typescript` grammar offline; `tsc` and `Bun` are design-time verification oracles only. |

## Consequences

- Same-class `this.name(...)` calls to unique ordinary `private` instance
  methods on undecorated base-less classes become `CALLS` facts in `.ts` and
  `.tsx` units.
- Calls to `public`, `protected`, or default-public `this.name(...)` methods,
  `#private` ECMAScript methods (still uncovered definitions), `super.name()`,
  arbitrary value receivers (`service.request()`), constructor parameter
  properties (`this.backlogChanged()`), and reloadable function parameters
  (`place(...)`) remain `unresolved`.
- `semidx_health` (`detail: "full"`), `docs/spec/capability_matrix.md`,
  `SPEC.md`, and `MEMORY.md` update in the Stage 2 commit that implements this
  rule.

## Verification Evidence And Planned Checks

[Plan 043](../plans/043_focused_impact_queries_and_typescript_receiver_calls.md)
Stage 2 must verify:

- positive `this.start()` resolution on an undecorated class (with and without
  `implements`, and from a nested `arrow_function`), matching `tsc 5.9.3` /
  `Bun 1.5.0` Probes `P1` and `P2`;
- refusal with explicit reasons for: `public` / `protected` / default-public
  methods, `extends Base`, decorated class or method, `static` caller or target,
  explicit `this` parameter (`Probe N7`), nested `function` expression/declaration
  (`Probe N5`), nested object-literal method (`Probe N6`), optional chaining
  `this?.start()` / `this.start?.()` (`Probe N10`), constructor parameter
  property or field callback (`Probe N9`), computed class member or `static`
  block, reassignment `this.start = ...` (`Probe N8`), `super.start()`,
  unrelated same-name method on another class, and the reloadable `place(...)`
  parameter call;
- incremental edit-history parity against a fresh index across adding, editing,
  re-exposing as `public`, mutating, deleting, and restoring the `private`
  method or adding `extends` to the class; and
- live replay on `AISymphony` (`7bbe3b7`) recovering `Backend.request` ->
  `Backend.start` at `vscode/src/extension.ts` with zero new false facts on the
  other frozen cases.
