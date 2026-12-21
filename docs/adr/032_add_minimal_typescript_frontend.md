---
title: "Add a minimal TypeScript frontend"
doc_type: "adr"
lifecycle: "accepted"
status: "accepted"
agent_action: "reference_for_context"
updated: "2026-12-20"
---

# 032: Add A Minimal TypeScript Frontend

## Feature Or Dependency

Polyglot repositories indexed with the local MCP preview — starting with the
operator's `AISymphony` repository, where TypeScript accounts for 30 tracked
files (5,557 lines) alongside Elixir — hold substantial TypeScript modules
connected by explicit relative ES imports. `semidx` has no TypeScript frontend,
so `.ts` and `.tsx` files are omitted from discovery, emit no diagnostics, and
leave half of such a working copy invisible to `semidx_outline`,
`semidx_repo_map`, `semidx_find_definitions`, `semidx_references`, and
`semidx_call_path`.

At the same time, standalone `.sql` support was evaluated against the same
polyglot workload (`priv/paradedb/*.sql` migrations plus SQL embedded in Elixir
and TypeScript) and intentionally deferred to
[Idea 015](../ideas/015_cross_language_edges.md):

- ordered DDL migrations (`CREATE TABLE`, `ALTER TABLE`, `DROP`/`CREATE TRIGGER`,
  and string-quoted `$$ ... $$` `sql`/`plpgsql` bodies) mutate schema state over
  time rather than defining self-contained lexical units, and repository-wide
  table or column name matching is forbidden by
  [ADR 003](003_reject_name_match_assertions.md);
- the high-value impact question ("which Elixir or TypeScript callers read or
  write this table or invoke this SQL function?") crosses embedded SQL string
  literals in host languages rather than staying inside `.sql` files.

This record therefore admits a minimal first TypeScript slice (`.ts` and `.tsx`)
covering definitions, containment, same-unit bare value calls and simple type
references, and cross-unit calls and type references through explicit relative
ES imports, while deferring SQL to cross-language schema-boundary work.

The parser dependency is `tree-sitter/tree-sitter-typescript` tag `v0.23.2`
(commit `f975a621f4e7f532fe322e13c4f79495e0a7b2e7`, ABI 14 in both the
`typescript` and `tsx` grammars and their external scanners), pinned by full
commit SHA and compiled locally from C sources under
[ADR 002](002_local_tree_sitter_parser_dependency.md). Stage 0 compiler,
runtime, and CST probes are recorded in
[the Plan 039 Stage 0 evidence](../reports/039_minimal_typescript_frontend_evidence/README.md).

The implementation plan is
[039: Minimal TypeScript Frontend](../plans/039_minimal_typescript_frontend.md).
If [ADR 030](030_on_demand_language_packages.md) and
[Plan 036](../plans/036_on_demand_language_analyzer_packages.md) land first, the
same frontend semantics and batch contract apply whether compiled into the
bundled distribution or shipped as a first-party analyzer worker.

## Decision

### Source units, grammars, and scan policy

- Files ending in `.ts` or `.tsx`, **except** ambient declaration files ending
  in `.d.ts`, are `typescript` source units (`model.Language.typescript`).
  `languages.forPath` must reject `.d.ts` before matching `.ts`. Ambient files
  (`.d.ts`, `.d.mts`, `.d.cts`), module-format variants (`.mts`, `.cts`), and
  untyped JavaScript (`.js`, `.jsx`, `.mjs`, `.cjs`) are not source units in
  this slice.
- `scripts/setup-tree-sitter-grammars.sh` pins `tree-sitter-typescript` by full
  commit id. Because upstream `tree-sitter-typescript` places its two generated
  grammars in `typescript/src/` and `tsx/src/` sharing `common/scanner.h`,
  `build.zig` compiles both subdirectories with their external `scanner.c` files
  and exposes both `Grammar.typescript` (used for `.ts`) and `Grammar.tsx` (used
  for `.tsx`) through `src/frontend/tree_sitter.zig`. Build and indexing perform
  no network access.
- `default_excluded_directories` already excludes `node_modules` and `build`;
  this decision adds `dist` and `.next` so transpiled and bundled outputs under
  a project root do not flood scans or shadow source units. Changing the default
  exclusion list changes `source_state_id` under default scan options, so pinned
  working-copy sync vectors are recomputed from the implementation in the same
  stage.

### Definitions

Producer `frontend.typescript` records, as `definition` facts:

- top-level named `function` and generator `function*` declarations, whether
  plain, `export`, or `export default` (role `function`);
- top-level `const` variable declarators whose pattern is a plain identifier
  bound directly to an `arrow_function` or `function_expression` (role
  `function`);
- top-level named `class` and `abstract class` declarations, plain, `export`, or
  `export default` (role `class`), and direct named `method_definition` members
  in their body whose property name is a plain `property_identifier` and whose
  kind is an ordinary method — excluding `constructor`, `get`/`set` accessors,
  field initializers, `private_property_identifier` (`#m`), and computed
  property names `[expr]()` (role `method`, `container_path` naming the class);
- top-level `interface` declarations (role `interface`), `type` alias
  declarations (role `typealias`), and `enum` declarations (role `enum`).

TypeScript overload signatures without a body (`function_signature` nodes such
as `function f(x: string): void;`) preceding an implementation
`function_declaration` of the same name in the same scope do not create separate
entities; the single implementation declaration with a body owns the callable
definition. A standalone `function_signature` with no matching implementation in
the scope, an `abstract_method_signature`, a `namespace` / `module` block, or an
anonymous `export default` expression is reported as an `unsupported_construct`
diagnostic rather than silently dropped.

Identity is unit scope, language, role, name, and `container_path`, with no
parameter signature: body and parameter edits preserve identity, and renaming is
observable identity loss (with renamed class methods reported via the existing
same-name container replacement).

Extension labels stay in the `typescript` namespace:

- `typescript.construct`: `function`, `arrow_function`, `function_expression`,
  `class`, `method`, `interface`, `type_alias`, `enum`;
- `typescript.async = true` on `async` functions, arrow functions, and methods;
- `typescript.generator = true` on generator functions and methods;
- `typescript.abstract = true` on abstract classes and abstract methods (if
  bodyless abstract methods remain unsupported in Stage 1, only abstract classes
  carry it);
- `typescript.static = true` on `static` methods;
- `typescript.exported = named` when the declaration is uniquely exported by its
  declared name (via `export <decl>` or a same-unit `export { name }` with no
  aliasing or duplicate export) in a unit without `export *`, and
  `typescript.exported = default` on `export default` named declarations;
- `typescript.space`: `value` (`function`, arrow/function `const`), `type`
  (`interface`, `type_alias`), or `value_and_type` (`class`, `enum`).

Relationships: `file DEFINES function|class|interface|typealias|enum` and
`class DEFINES method`. No shared-core `module` or `IMPORTS` kind is admitted.

### Rule 1: Same-File Bare Value Calls

Inside the body of every covered callable (`function` or `method`), including
nested arrow functions, function expressions, and block scopes (whose calls are
attributed to the enclosing covered callable; nested `class` declarations inside
bodies are not walked and emit `unsupported_construct`), a call expression whose
callee is a bare `identifier` `name(...)` is a `CALLS` fact to the unit's
top-level `function` definition `name` when all of the following hold:

1. No value binding anywhere in the enclosing covered callable's subtree —
   including a `function_expression`'s own optional inner `name` identifier
   (Probe `n09`), parameters, destructuring patterns, rest parameters,
   `var`/`let`/`const` declarators, nested `function` or `class` declarations,
   or `catch` clause bindings — binds `name` (lexical scope inside the callable
   is intentionally over-approximated, so shadowing can only turn a candidate
   into `unresolved`, never a false fact).
2. Neither the callable nor module scope contains `with` or a direct `eval(...)`
   call, which can introduce dynamic lexical bindings in non-strict or sloppy
   contexts.
3. Module-level value space binds `name` **exactly once** across the entire unit
   (counting every `var`, `let`, `const`, `function`, `class`, `enum`,
   `namespace`/`module`, and value `import` binding outside covered callable and
   class bodies, including inside module-level control-flow blocks). Type-only
   declarations (`interface`, `type`, `import type`, and `import { type X }`)
   live solely in TypeScript's type space and neither count as value bindings
   nor shadow a value call.
4. That single module-level value binding is an undecorated covered top-level
   callable (`function` declaration or `const` arrow/function expression; `let`
   and `var` callables may be reassigned and remain unresolved; a `function`
   declaration is as mutable, so an assignment to its name anywhere in the unit,
   in whatever scope, refuses the target and withholds
   `typescript.exported = named` (added 2026-12-20, Plan 039 review), and the
   same holds for a `class` declaration under Rule 3 `extends`; `class` targets
   require `new` in TypeScript and are not bare-call targets).

### Rule 2: Explicit Relative ES-Import Calls

A top-level static `import` statement with a string-literal module specifier
beginning with `"./"` or `"../"` establishes local import bindings as analysis
context (not entities and not `IMPORTS` edges) when the specifier stays within
`--root` after lexical `.` / `..` normalization.

Without reading `tsconfig.json` or `package.json`, a normalized root-relative
specifier `S` maps to an indexed `typescript` provider unit under three
deterministic resolution cases:

1. **Explicit TypeScript extension:** `S` ends in `.ts` (and not `.d.ts`) or
   `.tsx` (as used in Bun, Deno, and `allowImportingTsExtensions`), matching the
   one live `typescript` unit at exact path `S`.
2. **TypeScript ESM `.js` / `.jsx` specifier mapping:** `S` ends in `.js` or
   `.jsx` and **no** file exists on disk at exact path `S` (checked against the
   scan inventory / omitted non-TS paths, or refused when a `.js`/`.jsx` sibling
   cannot be ruled out — see Rule 4); `.jsx` maps to `S_stem ++ ".tsx"`, and
   `.js` maps to the unique live unit among `S_stem ++ ".ts"` and
   `S_stem ++ ".tsx"` (if both exist, resolution refuses with
   `ambiguous_relative_module`).
3. **Extensionless relative path:** `S` carries none of the extensions above and
   resolves only when **exactly one** live `typescript` unit exists among the
   four standard candidates `S ++ ".ts"`, `S ++ ".tsx"`, `S ++ "/index.ts"`, and
   `S ++ "/index.tsx"` (and no sibling `.d.ts` / `.js` / `.jsx` ambiguity applies
   under Rule 4). Zero matches yield `missing_relative_module`; two or more
   matches yield `ambiguous_relative_module`. When the one match is an index
   module and `S/package.json` exists, resolution refuses with
   `directory_package_manifest` (Rule 4).

Given a uniquely resolved, `current` provider unit without `export *`:

- **Named import call:** `import { exported } from "./rel"` or
  `import { exported as local } from "./rel"` (where the specifier is not marked
  `type`, `local` is bound once in module value space and unshadowed in the
  enclosing callable under Rule 1 checks 1–3) resolves a bare call `local(...)`
  to the provider's unique covered top-level `function` carrying
  `typescript.exported = named` and `name = exported`.
- **Namespace import call:** `import * as ns from "./rel"` (where `ns` is bound
  once in module value space and unshadowed in the enclosing callable) resolves
  a member call `ns.exported(...)` (plain `member_expression` with object
  `identifier` `ns` and `property_identifier` `exported`, not optional-chained
  computation) to the provider's unique covered top-level `function` carrying
  `typescript.exported = named` and `name = exported`.

### Rule 3: Simple Type-Space References

Inside a covered top-level declaration or covered class method — specifically in
parameter type annotations, return type annotations, `interface` `extends`,
`class` `extends` / `implements`, and `type` alias right-hand sides — a simple
`type_identifier` `T` (not a qualified `A.B` type path) is a `REFERENCES` fact
from the enclosing covered definition when:

1. No enclosing `type_parameters` list on the definition (or enclosing class,
   for a method) declares a type parameter named `T`.
2. Module-level type space binds `T` **exactly once** (counting `interface`,
   `type`, `class`, `enum`, `namespace`, and type-capable `import` specifiers,
   while ignoring value-only `const`/`let`/`var`/`function` declarations).
3. Either:
   - `T` is a covered definition in the same unit whose `typescript.space` is
     `type` or `value_and_type`; or
   - `T` comes from an established relative named import
     (`import { T } from "./rel"` or `import type { T } from "./rel"`, with
     optional `as`) whose uniquely resolved `current` provider has no
     `export *` and exports a single covered definition `T` with
     `typescript.exported = named` and `typescript.space` in
     `{type, value_and_type}`.

### Rule 4: Provider Dependencies, Sibling-File Honesty, And Exact-Path Upkeep

- **Present provider dependency:** Every cross-unit `CALLS` or `REFERENCES` fact
  under Rules 2 and 3 declares a dependency on the resolved provider unit, so
  any edit, removal, or export-shape change in the provider reanalyzes the
  importer.
- **Unindexed JS/d.ts sibling guard:** Because `.js`, `.jsx`, and `.d.ts` are
  not TypeScript source units, discovery records a lightweight set of observed
  non-unit TypeScript-neighbor paths (or scan policy checks) so Rule 2 never
  maps `./foo.js` or `./foo` to `foo.ts` when an actual `foo.js`, `foo.jsx`, or
  `foo.d.ts` file sits beside it in the working copy; such a specifier stays
  unresolved (`shadowed_by_unindexed_sibling`) rather than risking a false fact.
- **Directory `package.json` guard (added 2026-12-20, Plan 039 review):** a
  directory import honors the `main` of `S/package.json` at runtime and its
  `types` in the type checker before `S/index.ts`. `Bun 1.5.0` runs the `main`
  target and `bun check 1.5.0` types against either field's target. The manifest
  is not read, so its presence alone withholds a match on an index module
  (`directory_package_manifest`). A file match (`S.ts`, `S.tsx`) wins over the
  directory and is unaffected.
- **Absent and competing candidate hints:** For every candidate path a relative
  specifier tests (`S.ts`, `S.tsx`, `S/index.ts`, `S/index.tsx`, plus competing
  sibling paths and `S/package.json`), the importer records exact normalized root-relative path
  reader hints in `Upkeep` (following the exact-path aspect model of
  [ADR 031](031_resolve_zig_container_qualified_and_typed_receiver_calls.md)
  Rule 4). Adding, removing, or moving a file at any candidate path wakes only
  the importers that probed that exact path — turning a previously missing
  import into a fact, or turning a previously unique extensionless import into
  `ambiguous_relative_module` if a second candidate appears.

### Refusals And Unsupported Constructs

Every other call in a covered body is recorded as an unresolved `CALLS` with a
structured designator ([ADR 010](010_designator_is_a_structured_name.md):
qualifier set only when the prefix is an established namespace import alias;
otherwise bare final property identifier, or empty name for computed callees)
and an explicit reason family:

- receiver and method calls (`this.m()`, `obj.m()`, `super.m()`, chained calls);
- `new C(...)` constructor calls and tagged template calls;
- JSX component invocations (`<View />`);
- `export default` imports, re-exports (`export { x } from "./other"`,
  `export * from "./other"`), dynamic `import(...)`, and CommonJS `require(...)`;
- bare package specifiers (`"vscode"`, `"node:fs"`), `#imports`, and
  `tsconfig.json` `paths` / `baseUrl` aliases;
- decorated classes/methods or reassigned (`let`/`var`) callables.

Uncovered module-level statements (top-level expression statements, control-flow
blocks, non-function variable declarations, `export *`, re-exports, ambient
`declare` statements, `namespace` blocks) and uncovered class members
(constructors, fields, getters/setters, static blocks, private `#name` methods,
computed methods) emit per-kind `unsupported_construct` diagnostics. A parse
with syntax errors yields `analysis_failed` (leaving prior assertions `stale`);
a clean unit with no covered definitions and no withheld declarations yields
`confirmed_absence`.

## Rationale

- **High leverage on real polyglot repositories:** Adding TypeScript covers the
  second half of `AISymphony` (`scripts/*.ts` -> `scripts/lib/*.ts` and
  `vscode/src/*.ts`) and unlocks the primary frontend/tooling language needed
  before any cross-language edges ([Idea 015](../ideas/015_cross_language_edges.md))
  can be tested on TypeScript-to-backend repositories.
- **Relative imports included from day one:** Unlike Java same-package lookup,
  TypeScript modules almost never put collaborating scripts and libraries in a
  single file; in `AISymphony`, nearly every CLI script imports `./lib/db.ts`,
  `./lib/history.ts`, or `./lib/projects.ts`. Admitting deterministic relative
  ES imports in the minimal slice makes `semidx_call_path` immediately useful
  across files (satisfying the [Plan 034](../plans/034_cross_file_call_paths_for_all_preview_languages.md)
  cross-file bar) without interpreting `tsconfig.json` or `node_modules`.
- **Separate value and type spaces:** TypeScript routinely declares `type Foo`
  or `interface Foo` alongside functions or imports `type` specifiers; tracking
  value space separately from type space avoids both false shadowing and false
  call targets.
- **Why SQL waits:** Without a migration-ordered schema catalog and host-string
  SQL extraction, a standalone `.sql` frontend would either emit mostly
  unresolved/unsupported noise or violate [ADR 003](003_reject_name_match_assertions.md)
  by guessing table linkages by name. Deferring SQL to Idea 015 keeps `semidx`
  aligned with [the adoption strategy](../design/002_product_adoption_strategy.md)
  (*trust before language count*).

## Constitutional Decision Test

| Constitution §11 question | Decision |
| --- | --- |
| 1. Semantic graph as source of truth | Facts come strictly from `frontend.typescript` syntax analysis and verified relative-path provider facts. No repository-wide name match or heuristic text lookup creates an assertion ([ADR 003](003_reject_name_match_assertions.md)). |
| 2. Nodes as entities, not chunks | Functions, classes, methods, interfaces, type aliases, and enums are `definition` entities; byte/line ranges remain source evidence only. |
| 3. Exact, unresolved, and approximate stay distinct | Calls and type references become `fact` only when every lexical, space, and relative-resolution rule holds; all other calls/references stay `unresolved` with explicit reason families, uncovered syntax emits `unsupported_construct`, and no `approximate` assertion is emitted. |
| 4. Stable semantic identity | Entity identity uses unit scope, language, role, name, and `container_path` — never byte offsets or Tree-sitter node ids. Body and signature edits preserve identity; renames produce observable identity loss. |
| 5. Incrementality and consistent observation | Present providers use explicit dependency declarations; absent or competing relative-import candidates use exact-path `Upkeep` reader hints. Consumers observe immutable published snapshots. |
| 6. Language frontends preserve meaning | TypeScript constructs, `async`/`generator`/`static`, export forms, and value-vs-type space stay in `typescript.*` extension labels without adding shared-core kinds or flattening semantics. |
| 7. Consumers do not define the model | MCP tools gain `typescript` in language filters and report coverage in `semidx_health`; no MCP or CLI convenience shapes graph entities or resolution rules. |
| 8. Local operation without mandatory outbound data | `tree-sitter-typescript` (`typescript` and `tsx`) is fetched only by `scripts/setup-tree-sitter-grammars.sh`; builds, scans, analysis, and queries run completely offline. |

## Consequences

- `.ts` (excluding `.d.ts`) and `.tsx` become indexed `typescript` source units,
  and `dist` and `.next` join `default_excluded_directories` (updating pinned
  working-copy sync identity vectors).
- `build.zig` and `scripts/setup-tree-sitter-grammars.sh` compile both
  `typescript/src` and `tsx/src` (plus shared `common/` headers and external
  scanners) from one pinned `tree-sitter-typescript` checkout.
- No `tsconfig.json`, `package.json`, `node_modules`, `.d.ts`, `.js`/`.jsx`,
  receiver dispatch, barrel re-export, or SQL grammar enters this slice.
- SQL remains explicitly out of scope until a cross-language schema-boundary
  design under [Idea 015](../ideas/015_cross_language_edges.md) satisfies its
  promotion criteria.

## Verification Evidence And Planned Checks

[Plan 039](../plans/039_minimal_typescript_frontend.md) must verify, against
runtime/compiler probes (`bun` and `tsc`) and repository tests:

- `.ts` and `.tsx` map to `typescript`, while `.d.ts`, `.mts`, `.cts`, `.js`,
  and `.jsx` return `null`, and `node_modules`, `build`, `dist`, and `.next` are
  excluded;
- both `Grammar.typescript` and `Grammar.tsx` load at a compatible Tree-sitter
  ABI and exercise their external scanners (automatic semicolon insertion,
  template literals, JSX tags vs. generic `<T>(x: T) => T` arrow functions);
- covered functions, `const` arrow/function expressions, classes, direct
  methods, interfaces, type aliases, and enums emit `definition` and `DEFINES`
  facts with `typescript.*` labels, while constructors, accessors, fields,
  re-exports, and ambient declarations emit `unsupported_construct`;
- Rule 1 resolves unshadowed bare calls to unique covered callables, allows
  same-named `type`/`interface` declarations without false shadowing, and leaves
  shadowed, `let`/`var`-bound, decorated, `eval`/`with`-tainted, or class
  targets `unresolved` with distinct reasons;
- Rule 2 resolves explicit `.ts`/`.tsx`, ESM `.js`/`.jsx` -> `.ts`/`.tsx`, and
  unique extensionless relative imports (`./lib/db` and `./dir/index.ts`), and
  refuses ambiguous multi-candidate matches, unindexed `.js`/`.d.ts` siblings,
  `export *` providers, root-escaping specifiers, and bare package imports;
- Rule 3 records `REFERENCES` for unshadowed simple type identifiers locally and
  across `import` / `import type`, while withholding shadowed type parameters
  and qualified `A.B` type names;
- Rule 4 reanalyzes importers when an absent relative provider is added, moved,
  edited, shadowed by a second candidate, or deleted, matching a fresh index at
  every step without waking unrelated units; and
- a real-source MCP replay on `AISymphony` traces an exact cross-file
  `semidx_call_path` from a `scripts/*.ts` CLI entry point into
  `scripts/lib/*.ts`.
