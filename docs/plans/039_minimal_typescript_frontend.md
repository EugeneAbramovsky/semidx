---
title: "Minimal TypeScript frontend"
doc_type: "plan"
lifecycle: "completed"
status: "completed"
agent_action: "historical_reference_only"
updated: "2026-12-20"
---

# 039: Minimal TypeScript Frontend

## Goal

Make TypeScript (`.ts` and `.tsx`) source in an indexed repository visible and
navigable in the semantic graph under
[ADR 032](../adr/032_add_minimal_typescript_frontend.md):

- `.ts` (excluding `.d.ts`) and `.tsx` files become `typescript` source units;
- covered top-level callables (`function` declarations and `const`
  arrow/function expressions), classes, direct methods, interfaces, type
  aliases, and enums become `definition` and `DEFINES` facts;
- same-file bare value calls, explicit relative ES-import calls (named and
  namespace imports across `.ts`/`.tsx`, ESM `.js`/`.jsx` mappings, and unique
  extensionless paths), and simple type-annotation / `extends` / `implements`
  references become exact `CALLS` and `REFERENCES` facts with provider
  dependencies and exact-path `Upkeep` hints; and
- everything outside those rules is reported as `unresolved` with a structured
  designator and reason family or as `unsupported_construct`, never guessed.

Standalone `.sql` indexing is intentionally excluded and deferred to
[Idea 015](../ideas/015_cross_language_edges.md) until cross-language
schema-mediated edges are specified.

Progress log:
[039: Minimal TypeScript Frontend Progress](../reports/039_minimal_typescript_frontend_progress.md)
(Stage 0 probes:
[evidence](../reports/039_minimal_typescript_frontend_evidence/README.md)).

## Start And Stop Rules

- **Start rule:** Begin Stage 0 only after the operator accepts
  [ADR 032](../adr/032_add_minimal_typescript_frontend.md) and confirms priority
  relative to active work ([Plan 038](038_zig_container_and_typed_receiver_calls.md),
  [Plan 017](017_adoption_baseline_and_priority_selection.md), and
  [Plan 036](036_on_demand_language_analyzer_packages.md)). When transitioning
  this plan from `planned` to `in_progress`, create its companion progress log at
  `docs/reports/039_minimal_typescript_frontend_progress.md` in the same commit
  so `scripts/check-plan-status.sh` stays clean.
- **Packaging branch (`Plan 036` interaction):**
  - If executed *before* [Plan 036](036_on_demand_language_analyzer_packages.md)
    lands, compile `frontend.typescript` into the standard bundled build
    alongside the existing seven languages.
  - If executed *after* Plan 036's worker/catalog boundary is active, implement
    the same `src/frontends/typescript.zig` batch producer and register
    `typescript` in both the bundled build and the first-party analyzer catalog
    using Plan 036's manifest and equivalence harness.
- **Stop rule:** If Stage 0 compiler/runtime probes (`tsc` / `bun`) or grammar
  ABI checks reveal an ambiguity in ADR 032's lexical, dual-space, or relative
  specifier rules, narrow the rule in ADR 032 and record the blocker in the
  progress log before proceeding to Stage 1.

## Scope

- Pinned `tree-sitter/tree-sitter-typescript` checkout in
  `scripts/setup-tree-sitter-grammars.sh` and `build.zig`, compiling both
  `tree-sitter-typescript/typescript` (`src/parser.c` + `src/scanner.c`) and
  `tree-sitter-typescript/tsx` (`src/parser.c` + `src/scanner.c`) with the
  shared `tree-sitter-typescript/common` header path.
- `Grammar.typescript` and `Grammar.tsx` in `src/frontend/tree_sitter.zig`,
  `model.Language.typescript`, `.ts` / `.tsx` discovery in
  `src/source/languages.zig` with explicit `.d.ts` rejection, and `typescript`
  arms in all exhaustive language switches.
- `dist` and `.next` added to `default_excluded_directories` in
  `src/source/scan.zig`, with pinned working-copy sync identity vectors in
  `src/source/identity.zig` and `fixtures/working_copy_sync/identity_vectors.md`
  recomputed from the implementation.
- `src/frontends/typescript.zig` and repository analysis-context wiring in
  `src/frontends/root.zig` implementing ADR 032 definitions, Rule 1 (same-file
  bare value calls), Rule 2 (explicit relative ES-import calls), Rule 3 (simple
  type-space `REFERENCES`), and Rule 4 (provider dependencies, unindexed
  `.js`/`.jsx`/`.d.ts` sibling guard, and exact-path `Upkeep` reader hints).
- MCP discovery (`semidx_health` full coverage note and parser availability) and
  `language = "typescript"` filtering across MCP tools.
- Real-source replay on a local checkout of `AISymphony` (tracing cross-file
  CLI-to-lib calls across `scripts/*.ts` and `scripts/lib/*.ts`) plus updates to
  `docs/spec/capability_matrix.md`, `SPEC.md`, `docs/mcp/local_preview.md`,
  `README.md`, `docs/adr/README.md`, and `MEMORY.md`.

## Non-Scope

- Ambient declaration files (`.d.ts`, `.d.mts`, `.d.cts`), `.mts`/`.cts`, and
  JavaScript files (`.js`, `.jsx`, `.mjs`, `.cjs`).
- Reading or evaluating `tsconfig.json` (`paths`, `baseUrl`, `rootDirs`),
  `package.json` (`exports`, `imports`), or `node_modules`.
- Receiver and method dispatch (`obj.m()`, `this.m()`, `super.m()`), `new C()`,
  JSX element target resolution (`<Comp />`), decorators, `export default`
  import resolution, barrel and named re-exports (`export *`,
  `export { x } from`), dynamic `import()`, and CommonJS `require()`.
- SQL or PL/pgSQL grammars, migration catalogs, or embedded SQL string analysis
  (deferred to [Idea 015](../ideas/015_cross_language_edges.md)).
- New shared-core kinds (`module`, `IMPORTS`), persistence, or semantic contract
  versioning.

## Sources Of Truth

- [ARCHITECTURE_CONSTITUTION.md](../../ARCHITECTURE_CONSTITUTION.md) §3–§8, §11.
- [ADR 002](../adr/002_local_tree_sitter_parser_dependency.md),
  [ADR 003](../adr/003_reject_name_match_assertions.md),
  [ADR 010](../adr/010_designator_is_a_structured_name.md),
  [ADR 014](../adr/014_distinguish_snapshot_analysis_from_working_copy_sync.md),
  [ADR 031](../adr/031_resolve_zig_container_qualified_and_typed_receiver_calls.md)
  (exact-path reader hints), and
  [ADR 032](../adr/032_add_minimal_typescript_frontend.md).
- [SPEC.md](../../SPEC.md#mcp-capability-discovery),
  [CORE.md](../../CORE.md), [MEMORY.md](../../MEMORY.md), and
  [docs/spec/capability_matrix.md](../spec/capability_matrix.md).

## Plan-Level Decisions

- **Dual-grammar single language:** `model.Language` gains one value,
  `typescript`, while `tree_sitter.Grammar` gains `typescript` and `tsx`. The
  TypeScript frontend selects `Grammar.tsx` when the unit path ends in `.tsx`
  and `Grammar.typescript` when it ends in `.ts`, because `<T>(x: T) => x` is a
  generic arrow function in `.ts` and ambiguous with JSX in `.tsx`.
- **Checkout layout in `build.zig` and release packaging:**
  `scripts/setup-tree-sitter-grammars.sh` fetches one `tree-sitter-typescript`
  checkout pinned to tag `v0.23.2`, commit
  `f975a621f4e7f532fe322e13c4f79495e0a7b2e7` (ABI 14 in both grammars);
  `grammar_checkouts` lists `"tree-sitter-typescript/typescript"` and
  `"tree-sitter-typescript/tsx"` (their `scanner.c` files include
  `"../../common/scanner.h"` by relative quote path), and
  `scripts/package-release.sh` is updated in Stage 1 so its parser and license
  verification handles the two-subdirectory `tree-sitter-typescript` checkout.
- **Producer version:** `frontend.typescript` at `plan-039+ts-abi<N>`.

## Stages

### Stage 0: Freeze Grammar Pin, Oracle Probes, And Real Replay Cards

Purpose: Verify ABI compatibility, AST node shapes, and TypeScript value/type
lookup semantics against a local oracle (`tsc --noEmit` / `bun`) before writing
the frontend.

Outputs:

- Pinned full commit SHA of `tree-sitter/tree-sitter-typescript` verified at
  Tree-sitter ABI 13–15.
- Positive and neighboring negative oracle probes covering: value vs. type space
  coexistence (`type helper = ...` beside `function helper()`), function
  overload signatures above an implementation, `let`/`var` reassignment vs.
  `const` arrow bindings, `.ts`/`.tsx`/`.js`-mapped/extensionless relative
  imports, `import type` erasure, and competing `foo.ts` + `foo/index.ts` or
  unindexed `.js`/`.d.ts` siblings.
- Three to five frozen impact cards on a pinned revision of `AISymphony` (for
  example tracing `scripts/history.ts` or `scripts/backlog.ts` into
  `scripts/lib/db.ts` `runSql` / `storeMessages`, and `vscode/src/extension.ts`
  into `vscode/src/agents.ts`).
- Companion progress log opened at
  `docs/reports/039_minimal_typescript_frontend_progress.md`.

DoD: Oracle probes and frozen replay cards are recorded in the progress log and
confirm ADR 032 Rules 1–4 with no unresolved semantic contradiction.

### Stage 1: Grammars, Discovery, Scan Exclusions, And Definitions

Purpose: Parse `.ts` and `.tsx` units locally, enforce `.d.ts` and `dist`/`.next`
exclusions, and emit covered `definition` and `DEFINES` facts with diagnostics.

Outputs:

- `scripts/setup-tree-sitter-grammars.sh`, `build.zig`, and
  `src/frontend/tree_sitter.zig` updated and tested for both
  `Grammar.typescript` and `Grammar.tsx` (including external scanner tests for
  template literals, ASI, generic arrow functions in `.ts`, and JSX in `.tsx`).
- `model.Language.typescript`, `src/source/languages.zig` (`.ts` and `.tsx`
  accepted; `.d.ts`, `.d.mts`, `.d.cts`, `.mts`, `.cts`, `.js`, `.jsx`
  rejected), `dist` and `.next` added to `default_excluded_directories`, and
  working-copy sync identity vectors recomputed.
- `src/frontends/typescript.zig` emitting `definition` and `DEFINES` facts,
  `typescript.*` labels, `unsupported_construct`, `analysis_failed`, and
  `confirmed_absence`.

DoD: `./scripts/check-zig-version.sh`, `zig build test-core -Dgrammars-dir=/nonexistent`,
and `zig build test` pass; body/signature edits preserve definition identity and
renames record identity loss.

### Stage 2: Same-File Bare Value Calls And Simple Type References

Purpose: Implement ADR 032 Rule 1 (same-file bare `CALLS`) and same-file Rule 3
(simple `type_identifier` `REFERENCES`).

Outputs:

- Callable body walk and over-approximated value-binding collector (parameters,
  destructuring, `var`/`let`/`const`, nested `function`/`class`, `catch`, plus
  `eval`/`with` refusal) separated cleanly from module type-space bindings.
- Type-annotation, `extends`, `implements`, and `type` alias walk recording
  same-unit `REFERENCES` where unshadowed by `type_parameters`.
- Unit tests for every positive case and every unresolved reason family in
  ADR 032 Rules 1 and 3, including value/type homonyms (`interface Foo` +
  `function Foo` or `type T` + `const x`), overload-signature merging, nested
  arrow attribution, and nested class refusal.

DoD: `zig build test` passes with dedicated tests for each Rule 1 and same-file
Rule 3 check and negative probe.

### Stage 3: Explicit Relative ES Imports And Exact-Path Upkeep

Purpose: Implement ADR 032 Rule 2, cross-file Rule 3, and Rule 4 (`Upkeep`
dependencies, sibling-file honesty, and exact-path reader hints).

Outputs:

- Static relative import resolver supporting explicit `.ts`/`.tsx`, ESM
  `.js`/`.jsx` -> `.ts`/`.tsx`, and unique extensionless candidates (`S.ts`,
  `S.tsx`, `S/index.ts`, `S/index.tsx`), plus named, aliased, `import type`, and
  `import * as ns` forms.
- Unindexed `.js`/`.jsx`/`.d.ts` sibling guard so relative specifiers never skip
  over an unindexed runtime or ambient sibling file on disk.
- Provider dependency declarations on present targets and exact-path reader
  hints in `Upkeep` for absent and competing candidate paths.
- Repository edit-history tests proving: missing provider added -> call becomes
  `fact`; second competing candidate (`foo/index.ts` beside `foo.ts`) added ->
  call becomes `ambiguous_relative_module`; competing candidate removed -> call
  returns to `fact`; provider export removed or `export *` added -> importer
  reanalyzed; unrelated file added -> importer untouched; fresh index matches
  incremental graph at every step.

DoD: `zig build test` and `zig build test-mcp` pass with full edit-history
equivalence against a fresh index.

### Stage 4: Real-Source Polyglot Replay, MCP Discovery, And Closure

Purpose: Verify `semidx-mcp` end to end on `AISymphony`, align all owned
documents, and close the plan.

Outputs:

- Full `semidx_health` coverage note and rule provenance verified in default and
  parser-unavailable configurations ([SPEC.md](../../SPEC.md#mcp-capability-discovery)).
- ReleaseSafe stdio replay on `AISymphony` verifying directory outline/map over
  both Elixir and TypeScript, frozen cross-file `semidx_call_path` cards across
  `scripts/*.ts` -> `scripts/lib/*.ts`, and an edit/sync/restore cycle matching
  a fresh process.
- Call coverage score computed from demonstrated evidence and recorded in
  `docs/spec/capability_matrix.md` and `README.md`, alongside updates to
  `SPEC.md`, `docs/mcp/local_preview.md`, `docs/adr/README.md`, and `MEMORY.md`.

DoD: `zig fmt --check build.zig src tests`,
`zig build test-core -Dgrammars-dir=/nonexistent`, `zig build test`,
`zig build test-mcp`, `zig build preview-gate`,
`./scripts/check-plan-status.sh --check`, and
`./scripts/check-register-status.sh --check` all pass; progress log and plan
marked `completed` after review acceptance.

## Verification Matrix

| Risk | Check |
| --- | --- |
| `.d.ts` ambient stubs ingested as `.ts` runtime units | `languages.forPath` unit tests for `.ts`, `.tsx`, `.d.ts`, `.d.mts`, `.d.cts`, `.mts`, `.cts`, `.js`, `.jsx` |
| `.ts` generic arrow `<T>(x: T) => x` misparsed as JSX or `.tsx` JSX rejected | Separate `Grammar.typescript` and `Grammar.tsx` adapter tests exercising external scanners |
| Type declaration falsely shadows a value function (or value binding satisfies a type reference) | Dual-space homonym tests for Rules 1, 2, and 3 |
| Reassigned `let`/`var` or destructured/local binding produces a false call fact | Per-binding-form negative tests in Rule 1 |
| Extensionless or `.js`-specifier import resolves past a real `.js`/`.d.ts` sibling or ambiguous `index.ts` | Sibling-shadowing and multi-candidate ambiguity tests in Rule 2 & Rule 4 |
| Incremental graph diverges after adding, moving, or deleting a candidate relative module | Multi-step edit-history test comparing incremental snapshot against a fresh index at every step |
| `dist` / `.next` exclusion silently breaks sync identity vectors | Recomputed pinned vectors in `fixtures/working_copy_sync/identity_vectors.md` and `zig build preview-gate` |
| Shared core picks up a C parser dependency | `zig build test-core -Dgrammars-dir=/nonexistent` |

## Drift Control

- **At plan readiness (2026-12-19):** Checked against
  `ARCHITECTURE_CONSTITUTION.md`, `CORE.md`, `SPEC.md`, `GLOSSARY.md` (no new
  project-wide terms outside TypeScript extension labels), `MEMORY.md`,
  `docs/BACKLOG.md`, `docs/design/001_project_roadmap.md`,
  `docs/ideas/015_cross_language_edges.md`, and `docs/adr/README.md`. No
  existing runtime behavior or capability matrix claim is altered while this
  plan is `planned` and ADR 032 is `proposed`.
- **At plan closure:** Align `docs/adr/032_add_minimal_typescript_frontend.md`
  and `docs/adr/README.md` (`accepted`), `docs/spec/capability_matrix.md`,
  `SPEC.md`, `docs/mcp/local_preview.md`, `README.md`, `docs/BACKLOG.md`, and
  `MEMORY.md` in the closing commit.
