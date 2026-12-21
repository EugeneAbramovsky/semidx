---
title: "Minimal TypeScript frontend progress"
doc_type: "progress_log"
lifecycle: "completed"
status: "completed"
agent_action: "historical_reference_only"
updated: "2026-12-20"
---

# 039: Minimal TypeScript Frontend Progress

Progress log for
[Plan 039](../plans/039_minimal_typescript_frontend.md) under
[ADR 032](../adr/032_add_minimal_typescript_frontend.md).

## Preconditions And Plan Readiness Gate, 2026-12-19

| Item | State |
| --- | --- |
| Baseline `semidx` revision | `904984a` on `dev`, clean working tree |
| Toolchains | `./scripts/check-zig-version.sh`: Zig `0.17.1` matches `.zigversion`; `tree-sitter 0.26.3`; `tsc 5.9.3`; `Bun 1.3.11` |
| Grammar pin selected | `tree-sitter/tree-sitter-typescript` tag `v0.23.2`, commit `f975a621f4e7f532fe322e13c4f79495e0a7b2e7` (`LANGUAGE_VERSION 14` in both `typescript/src/parser.c` and `tsx/src/parser.c`, `LICENSE` and `common/scanner.h` verified) |
| Polyglot replay corpus | Clean `git archive` export of `AISymphony` at `1a6f308a6bb4590e64de710be3a3d5faa582b769` (65 Elixir units currently indexed, 30 tracked `.ts` files / 5,557 lines currently unindexed) |
| Overlapping plans | Plans `015`, `017`, `033`, `035`, `036`, and `038` are open; `semidx` working tree is clean and operator authorized starting Plan 039 on 2026-12-19 |

Readiness check: no hard fail. Operator instruction on 2026-12-19 accepted
[ADR 032](../adr/032_add_minimal_typescript_frontend.md) and started Plan 039
ahead of Plan 036 (using the bundled build branch documented in Plan 039's
Start And Stop Rules).

## Stage 0: Freeze Grammar Pin, Oracle Probes, And Real Replay Cards

Status: **completed** (2026-12-19).

### Grammar Pin, ABI, And Build/Release Packaging Findings

- Verified `tree-sitter/tree-sitter-typescript` `v0.23.2`
  (`f975a621f4e7f532fe322e13c4f79495e0a7b2e7`):
  - `typescript/src/parser.c` and `tsx/src/parser.c` both declare
    `#define LANGUAGE_VERSION 14`, matching Kotlin and Swift inside the
    runtime's supported ABI window (13–15).
  - `typescript/src/scanner.c` and `tsx/src/scanner.c` include
    `"../../common/scanner.h"` via relative quote-include from their own
    directory, and root `LICENSE` (MIT) is present.
  - Representing the two grammars in `build.zig` `grammar_checkouts` as
    `"tree-sitter-typescript/typescript"` and `"tree-sitter-typescript/tsx"`
    reuses `resolveParserDeps` and `addParserDeps` without special-casing
    `src/parser.c` or `src/scanner.c` paths.
  - **Release-script check caught during Stage 0:** `scripts/package-release.sh`
    currently loops `grammars="clojure java zig python elixir kotlin swift"` and
    checks `[ -f "$dir/src/parser.c" ]`. Stage 1 must update that check (or add
    the `typescript` layout branch checking `typescript/src/parser.c` and
    `tsx/src/parser.c` while reading `$dir/LICENSE` once) so release packaging
    never breaks.

### Oracle Probes And CST Verification

Nineteen probes (`p01`–`p10`, `n01`–`n09`) plus an angle-bracket cast grammar
probe were run against `tsc 5.9.3`, `Bun 1.3.11`, and `tree-sitter 0.26.3`;
full inputs, CST node shapes, and outputs live in
[the Stage 0 evidence file](039_minimal_typescript_frontend_evidence/README.md).

Key confirmations and two tightenings applied to ADR 032 on acceptance:

1. **Dual grammar is mandatory (`p10`, `angle.ts`):** `<T>(x: T): T => x` fails
   in `tsc --jsx preserve` as `.tsx` (`TS17008`), and `<number>x` parses cleanly
   as `type_assertion` under `Grammar.typescript` while failing with `ERROR`
   (exit 1) under `Grammar.tsx`.
2. **Sibling JS/d.ts guard is load-bearing (`n08`):** When both `sib.ts` and
   `sib.js` sit on disk and a unit writes `import { who } from "./sib.js"`,
   `tsc` (without `--allowJs`) checks `sib.ts` whereas `Bun 1.3.11` executes
   `sib.js` (`winner=js_sibling`). ADR 032 Rule 4's
   `shadowed_by_unindexed_sibling` refusal prevents a false `CALLS` fact.
3. **Named `function_expression` inner binding (`n09`, tightened in ADR 032):**
   In `const holder = function innerName(x) { ... innerName(x - 1) ... }`,
   `innerName` inside the body binds to `holder`'s own function expression even
   when module scope declares `function innerName`. ADR 032 Rule 1.1 explicitly
   includes a `function_expression`'s own inner `name` in the callable's local
   binding set.
4. **Overload and abstract signatures (`p03`, CST check, tightened in ADR 032):**
   `tree-sitter-typescript` parses bodyless function overloads as
   `function_signature` (distinct from `function_declaration`) and bodyless
   abstract methods as `abstract_method_signature` (distinct from
   `method_definition`), while abstract classes parse as
   `abstract_class_declaration`. Only `function_signature` nodes sharing a name
   with a same-scope `function_declaration` merge silently into that covered
   definition; standalone `function_signature` and `abstract_method_signature`
   nodes emit `unsupported_construct`.

### Frozen Real-Source Replay Cards (`AISymphony` at `1a6f308`)

Frozen before Stage 1 implementation against a clean `git archive` export of
`AISymphony` at `1a6f308a6bb4590e64de710be3a3d5faa582b769`:

| Card | Question | Source definition | Goal definition | Expected route / assertions | Family |
| --- | --- | --- | --- | --- | --- |
| C1 History CLI to psql | Does `history.ts` reach `runPsql` through project scope lookup? | `run`, `scripts/history.ts:138` | `runPsql`, `scripts/lib/db.ts:36` | `scope(...)` (`history.ts:165`) -> `resolveProject(...)` (`scripts/lib/history.ts:35`) -> `runSql(...)` (`scripts/lib/projects.ts:18`) -> `runPsql(...)` (`scripts/lib/db.ts:53`); 4 `CALLS` hops across 4 files | Extensionless relative ES imports + same-file bare call |
| C2 Chat spool flush | Does `agent_chat.ts` `main` reach `runPsql` when flushing the spool? | `main`, `scripts/agent_chat.ts:62` | `runPsql`, `scripts/lib/db.ts:36` | `sync(...)` (`agent_chat.ts:84`) -> `flush(...)` (`agent_chat.ts:47`) -> `storeMessages(...)` (`scripts/lib/chat.ts:283`) -> `runPsql(...)` (`scripts/lib/db.ts:105`); 4 `CALLS` hops across 3 files | `async` top-level `function`, same-file bare call, and relative ES imports |
| C3 VS Code agent action | Does `activate` in the VS Code extension reach `showExtension`? | `activate`, `vscode/src/extension.ts:138` | `showExtension`, `vscode/src/agents.ts:57` | `manageAgents(...)` inside nested webview listener arrow (`extension.ts:154`, attributed to `activate`) -> `showExtension(...)` (`vscode/src/agents.ts:31`); 2 `CALLS` hops across 2 files | Nested-arrow call attribution + extensionless relative import |
| C4 Type-space references | Do `showMessages` and `normalizeMessage` record exact type `REFERENCES`? | `showMessages` (`scripts/history.ts:107`), `normalizeMessage` (`scripts/lib/chat.ts:110`) | `Message` (`scripts/lib/history.ts:12`), `MessageEntry` (`scripts/lib/chat.ts:76`) | `showMessages` -> `REFERENCES` `Message` via inline `import { ..., type Message } from "./lib/history"`; `normalizeMessage` -> `REFERENCES` `MessageEntry` (same file) | Cross-file inline `import { type ... }` and same-file `type` alias `REFERENCES` |
| C5 Receiver boundary | Does `activate` falsely claim a call path to `Backend.start`? | `activate`, `vscode/src/extension.ts:138` | `Backend.start`, `vscode/src/extension.ts:24` | `service.request(...)` (`extension.ts:174`) and `this.start()` (`extension.ts:77`) are receiver/method calls outside ADR 032 | Out-of-scope boundary: must return `no_path` (`unresolved` receiver calls, never false facts) |

### Baseline Measurements On `AISymphony` (`1a6f308`)

Measured with `semidx-mcp 0.1.0-preview.5` (`semidx` `904984a`) over stdio
(`2026-07-28` protocol `_meta`):

- `source_state_id`: `ebba8397a69415383477ffada8f5042125c9d95ce27e82e3712f065a95f3415f`
- `units`: `65` total (`elixir: 65`, `0` TypeScript; all 30 `.ts` files absent
  from discovery, so C1–C5 endpoints return zero definitions)
- `graph`: `1` repository, `65` files, `452` definitions; `3,469` current
  assertions (`fact: 1,947`, `unresolved: 1,522`, `approximate: 0`)
- `initial_index_5_runs_s`: `0.056, 0.056, 0.056, 0.060, 0.057`

## Stage 1: Grammars, Discovery, Scan Exclusions, And Definitions

Status: **completed** (2026-12-19).

### Changes

- Pinned `tree-sitter/tree-sitter-typescript` `v0.23.2`
  (`f975a621f4e7f532fe322e13c4f79495e0a7b2e7`, ABI 14) in
  `scripts/setup-tree-sitter-grammars.sh`, added `"tree-sitter-typescript/typescript"`
  and `"tree-sitter-typescript/tsx"` to `build.zig` `grammar_checkouts`, updated
  `scripts/package-release.sh` for the two-subdirectory checkout and root MIT
  `LICENSE`, and added `Grammar.typescript` and `Grammar.tsx` with external
  scanner and `.ts`/`.tsx` divergence tests in `src/frontend/tree_sitter.zig`.
- Added `model.Language.typescript` (`src/core/model.zig`), mapped `.ts` and
  `.tsx` while rejecting `.d.ts` before `.ts` matching (`src/source/languages.zig`),
  added `dist` and `.next` to `default_excluded_directories` (`src/source/scan.zig`)
  with a discovery test (`src/source/discovery.zig`), and recomputed the two
  default-policy sync vectors in `src/source/identity.zig` and
  `fixtures/working_copy_sync/identity_vectors.md`.
- Implemented Stage 1 definition extraction and diagnostics in
  `src/frontends/typescript.zig` and wired dual-parser `.ts`/`.tsx` selection in
  `src/frontends/root.zig` (`tsx_parser` probed alongside `.typescript`):
  covered top-level `function`/generator declarations, `const` arrow/function
  expressions, `class`/`abstract class` and direct ordinary named methods,
  `interface`, `type` alias, and `enum` definitions with `typescript.*` labels,
  overload-signature merging, `#!/usr/bin/env` skipping, `analysis_failed`,
  `unsupported_construct`, and `confirmed_absence`.

### Verification

- `./scripts/setup-tree-sitter-grammars.sh`: exit 0 (`f975a62` checked out, `check_grammars_match_build` passed).
- `zig build test-core -Dgrammars-dir=/nonexistent --summary all`: 6/6 steps succeeded, 44/44 tests passed.
- `zig build test --summary all`: 26/26 steps succeeded, 415/416 tests passed (1 skipped).
- `zig fmt --check build.zig src tests`: exit 0.

## Stage 2: Same-File Value Calls And Type References

Status: **completed** (2026-12-19).

Scope: ADR 032 Rule 1 and the same-file portion of Rule 3. The TypeScript
frontend records bare calls to unique covered value bindings and simple
references to covered type declarations. It keeps value and type bindings
separate, attributes nested closure calls to the covered callable, and withholds
facts for shadowed, dynamic, or unsupported targets.

| Requirement | Failure risk | Lowest sufficient level | Boundary and negative case | Evidence |
| --- | --- | --- | --- | --- |
| Resolve lexical value calls | A shadowed occurrence becomes a false fact | Frontend integration | Same-name type and value, inner function name, object method parameter, module loop declaration, dynamic `eval` | Stage 2 tests in `src/frontends/root.zig` |
| Resolve local type references | A qualified or generic-local type resolves to a module declaration | Frontend integration | Parameters, return types, aliases and heritage resolve; shadowed and qualified forms stay unresolved | Stage 2 ADR 032 Rules 1 and 3 test |
| Preserve the supported call boundary | Unsupported forms gain exact targets or disappear | Frontend integration | A bare call remains a fact; constructor and tagged-template invocations stay unresolved | Stage 2 call-boundaries test |

### Review Findings

The initial Stage 2 checkout based on `28acd8a` passed the full Zig test lane
(416 passed, one skipped). A standalone MCP probe exposed three false facts and
one omitted assertion:

- **Module loop declarations:** the grammar splits `for (var name of ...)`
  into `kind` and `left` fields. The original module scan missed that binding.
  A local Node.js probe confirmed the replacement function runs. The frontend
  now counts the declaration and leaves the ambiguous call unresolved.
- **Nested object methods:** the call walk reached object method bodies, but
  the binding scan missed their parameters. The scan now records those
  parameters so calls through them stay unresolved.
- **Invocation forms:** a tagged template produced a bare-call fact and a
  constructor produced no assertion. Both now produce unresolved calls with
  the corresponding reason. The same regression fixture checks a neighboring
  bare call still resolves and the main Stage 2 test checks overload merging.

### Verification And Acceptance

- `./scripts/check-zig-version.sh`: Zig `0.17.1` selected and verified.
- `zig build test --summary all`: 26/26 steps succeeded, 417 passed and one
  skipped. `zig fmt --check build.zig src tests` and `git diff --check` passed.
- Repeated the MCP probe with the fixed binary: the loop-bound and method
  parameter calls, constructor and tagged template were unresolved. The
  neighboring bare call stayed a fact. Removing the shadowing bindings and
  syncing yielded the same calls as indexing the final bytes from scratch.

Review accepted the Stage 2 changes in this commit after one fix cycle against
the initial Stage 2 working copy above `28acd8a`. Semantic correctness and
supported coverage scored 2 (both Stage 2 tests); incremental equivalence
scored 2 (MCP replay); failure handling scored 2 for the tested unsupported
shapes (reasoned unresolved assertions). The fix scored 2 for root cause,
before/after evidence, neighboring counterexample and positive control (initial
and final MCP probes and the dedicated call-boundaries test).

## Stage 3: Explicit Relative ES Imports And Exact-Path Upkeep

Status: **completed** (2026-12-20).

### Changes

- Added `src/frontends/typescript_imports.zig` and wired `typescript_imports`
  across `src/frontends/root.zig` (`Analyzer.typescriptContext`) and
  `src/root.zig` (`Index.applyScan`, `renameUnit`, `removeUnit`, and `Upkeep`
  `hint_shape_before` / `hint_shape_after` / `collectHintOwed`).
- Extended `src/source/languages.zig` (`isTypeScriptSiblingPath` for `.d.ts`,
  `.js`, and `.jsx`), `src/source/scan.zig`, `src/source/discovery.zig`
  (`SourceScan.typescript_siblings`), and `src/source/identity.zig`
  (`semidx-source-state-v3` under the [ADR 014](../adr/014_distinguish_snapshot_analysis_from_working_copy_sync.md)
  D2 amendment, with recomputed default-policy vectors in
  `fixtures/working_copy_sync/identity_vectors.md`) so adding or removing a
  runtime/ambient `.js`, `.jsx`, or `.d.ts` sibling changes `source_state_id`
  and wakes affected TypeScript importers.
- Implemented ADR 032 Rules 2, 3, and 4 in `src/frontends/typescript.zig`:
  - deterministic relative specifier planning (`planModuleSpecifier`) for
    explicit `.ts`/`.tsx`, ESM `.js`/`.jsx` -> `.ts`/`.tsx`, and unique
    extensionless candidates (`S.ts`, `S.tsx`, `S/index.ts`, `S/index.tsx`);
  - named, aliased, `import * as ns` namespace `CALLS`, and `import` /
    `import type` / inline `import { type ... }` `REFERENCES` (including
    value-imported `class extends` while refusing `import type` `extends`);
  - separate value-space and type-space export accounting (`export type { fn }`
    never marks a callable runtime-exported, and `export *` withholds named
    exports);
  - provider `DraftDependency` declarations on resolved units, structured
    `Designator` qualifiers limited to established namespace aliases
    ([ADR 010](../adr/010_designator_is_a_structured_name.md)), and explicit
    refusals for `missing_relative_module`, `ambiguous_relative_module`,
    `shadowed_by_unindexed_sibling`, `scan_incomplete`, default imports,
    package specifiers, root-escaping paths, optional-chained calls, and
    dynamic `import(...)`.
- Added Stage 3 cross-file resolution tests in `src/frontends/root.zig`, reader
  hint + `FailingAllocator` consistency tests in
  `src/frontends/typescript_imports.zig`, and a multi-step repository
  edit-history test in `tests/vertical_slice_test.zig` verifying exact
  reanalysis counts and full `CALLS` + `REFERENCES` parity against a fresh
  index across missing-provider addition, competing `index.ts` addition and
  removal, `.js` and `.d.ts` sibling shadowing, `export` removal, `export *`
  addition, unrelated file edits, and provider moves.

### Verification

- `./scripts/check-zig-version.sh`: Zig `0.17.1` verified.
- `zig fmt --check build.zig src tests`: exit 0.
- `zig build test-core -Dgrammars-dir=/nonexistent --summary all`: passed.
- `zig build test --summary all` and `zig build test-mcp`: passed.

## Stage 4: Real-Source Polyglot Replay, MCP Discovery, And Closure

Status: **completed** (2026-12-20).

### MCP Discovery And Developer Harness Alignment

- Updated `typescript.capabilities.coverage_note` in
  `src/frontends/typescript.zig` so `semidx_health` (`detail: "full"`) exposes
  all ADR 032 definition, same-file bare call, relative ES-import call, type
  reference, sibling/gap refusal, and exact-path `Upkeep` rules before any
  symbol query ([SPEC.md](../../SPEC.md#mcp-capability-discovery)).
- Added `full semidx_health names the typescript rules and extensions, reports unavailable parser cleanly, and provenance names each rule`
  in `src/mcp/root.zig`, verifying `semidx_health` in both default
  (`available: true`, `.ts`/`.tsx` extensions, `plan-039+` producer version)
  and unavailable-parser (`available: false` with error message) modes, plus
  per-rule `resolution.method` provenance in `semidx_references` (`detail: "full"`).
- Added `.typescript` arms to `src/designator_shape.zig` and
  `src/claim_sample.zig` so all developer executables compile cleanly under
  `zig build` and `zig build -Doptimize=ReleaseSafe`.

### ReleaseSafe Polyglot Replay On `AISymphony` (`1a6f308`)

Replayed over stdio (`2026-07-28` `_meta`, `Bun 1.5.0` driver) with ReleaseSafe
`semidx-mcp` against the clean `AISymphony` archive at
`1a6f308a6bb4590e64de710be3a3d5faa582b769`:

| Metric | Stage 0 baseline (`904984a`) | Stage 4 (`Plan 039`) | Delta |
| --- | --- | --- | --- |
| `source_state_id` | `ebba8397...f3415f` (`v2`) | `52797d4f326abca112bea655b25416118edf587e0e4e63e6795dcf2fc95b938a` (`v3`) | TypeScript units + `dist`/`.next` policy + `.js`/`.jsx`/`.d.ts` sibling hash |
| Indexed units (`current`) | `65` (`elixir: 65`, `typescript: 0`) | `96` (`elixir: 65`, `typescript: 31`; `0` `pending`, `0` `stale`) | `+31` `.ts` units (`26` under `scripts/`, `5` under `vscode/`) |
| Definitions | `452` | `751` (`270` top-level TS + `29` TS class methods) | `+299` TypeScript definitions |
| Recorded assertions | `3,469` (`fact: 1,947`, `unresolved: 1,522`, `approximate: 0`) | `6,840` (`fact: 3,469`, `unresolved: 3,371`, `approximate: 0`) | `+1,522` current `fact` assertions, `0` approximate |
| Diagnostics | `analysis_failed: 0`, `analysis_unavailable: 0` | `analysis_failed: 0`, `analysis_unavailable: 0`, `unsupported_construct: 144` (`57` TS), `confirmed_absence: 14` (`2` TS) | Zero parse or availability failures |
| Initial index (5 runs, s) | `0.056, 0.056, 0.056, 0.060, 0.057` | `0.256, 0.216, 0.225, 0.227, 0.226` | ~0.225 s warm over all 96 Elixir + TypeScript units |

Frozen replay card outcomes:

- **C1 (`scripts/history.ts:run` -> `scripts/lib/db.ts:runPsql`):** `found` in
  **2 hops** (`150` inspected candidates) — `semidx_call_path` discovered a
  direct shorter route `run` (`scripts/history.ts:206`) -> `runSql`
  (`scripts/lib/db.ts:55`) -> `runPsql` (`scripts/lib/db.ts:39`), and segment
  queries also confirmed the 4-file chain `run` (`history.ts:167`) -> `scope`
  (`scripts/lib/history.ts:35`) -> `resolveProject`
  (`scripts/lib/projects.ts:18`) -> `runSql` (`scripts/lib/db.ts:55`) ->
  `runPsql`.
- **C2 (`scripts/agent_chat.ts:main` -> `scripts/lib/db.ts:runPsql`):** `found`
  in **4 hops** across 3 files (`118` inspected candidates): `main`
  (`agent_chat.ts:85`) -> `sync` (`agent_chat.ts:48`) -> `flush`
  (`scripts/lib/chat.ts:284`) -> `storeMessages` (`scripts/lib/db.ts:105`) ->
  `runPsql`.
- **C3 (`vscode/src/extension.ts:activate` -> `vscode/src/agents.ts:showExtension`):**
  `found` in **2 hops** across 2 files (`69` inspected candidates): `activate`
  (nested webview listener arrow at `extension.ts:166`) -> `manageAgents`
  (`vscode/src/agents.ts:32`) -> `showExtension`.
- **C4 (Type-space `REFERENCES`):** `showMessages` (`scripts/history.ts`) ->
  `REFERENCES` fact to `Message` (`scripts/lib/history.ts`, via inline
  `import { ..., type Message }`), and `normalizeMessage`
  (`scripts/lib/chat.ts`) -> `REFERENCES` fact to `MessageEntry`
  (`scripts/lib/chat.ts`).
- **C5 (`vscode/src/extension.ts:activate` -> `Backend.start`):** `no_path`
  (`117` inspected candidates), keeping receiver/method calls (`this.start()`,
  `service.request()`, `vscode.window.createOutputChannel()`) unresolved with
  zero false facts.
- **Edit / sibling-shadow / `semidx_sync` / restore parity:** Creating an
  unindexed `scripts/lib/projects.js` sibling triggered fail-closed preflight
  (`semidx_preflight_out_of_date`) before `semidx_sync`; syncing updated
  `source_state_id`, cut `run` -> `resolveProject` to `no_path`, and matched a
  fresh `semidx-mcp` server on entity counts, the unresolved count, and the
  TypeScript `DEFINES` relationships. Removing `projects.js`, dropping `export` on `resolveProject`,
  syncing (`no_path`), restoring `projects.ts`, and syncing again restored the
  original `source_state_id`, 2-hop `found` route, and the same parity with a
  fresh process. (Corrected 2026-12-20: this entry first claimed parity over
  every relationship, but the driver queried context by file path, which returns
  only the file's `DEFINES`. `CALLS` and `REFERENCES` parity rests on the Stage 3
  edit-history test and the review below.)

### Call Coverage Score And Document Alignment

- Computed TypeScript call coverage score at **5/10** (`Definitions: 2`,
  `Same-file: 1`, `Cross-file: 2` for named/aliased and namespace relative ES
  imports with value arguments, `Target selection: 0`, `Project context: 0`
  because `tsconfig.json` and `package.json` are not read).
- Aligned `docs/spec/capability_matrix.md`, `SPEC.md`,
  `docs/mcp/local_preview.md`, `README.md`, `docs/BACKLOG.md`, `MEMORY.md`, and
  `docs/plans/039_minimal_typescript_frontend.md`.

### Residual Risks And Intentional Non-Scope

- Receiver and method calls (`obj.m()`, `this.m()`, `super.m()`), `new C()`,
  JSX `<Comp />` invocations, `export default` imports, barrel/named re-exports
  (`export *`, `export { x } from`), `tsconfig.json` `paths`/`baseUrl`,
  `package.json` `exports`/`imports`, `node_modules`, `.d.ts`/`.mts`/`.cts`,
  and `.js`/`.jsx` remain intentionally unresolved or unsupported under
  [ADR 032](../adr/032_add_minimal_typescript_frontend.md).
- Standalone `.sql` and embedded host-language SQL strings remain deferred to
  [Idea 015](../ideas/015_cross_language_edges.md).

## Standalone Review After Closure, 2026-12-20

Reviewed revision: `b0fe29a`, plus the documentation left uncommitted after
closure. Oracles: `Bun 1.5.0` at runtime and `bun check` of the same version.
Each defect was reproduced over stdio with the ReleaseSafe `semidx-mcp` of that
revision.

### Findings

| # | Finding | Evidence before the fix | Disposition |
| --- | --- | --- | --- |
| 1 | False `CALLS` and `REFERENCES` facts through a directory import whose `package.json` redirects it | `import { pick } from "./lib"` with `lib/index.ts` and `lib/package.json` `main: "./main.ts"`: a fact to `index.ts`, while Bun runs `main.ts` and `bun check` types against it. With `types` alone, only the type checker follows it | fixed, `d1e5c02` |
| 2 | False facts to a reassigned `function` or `class` declaration | `target = () => "new"` after `function target()`: a fact to the declaration, while Bun calls the new function (`bun check` reports TS2630) | fixed, `fa500f7` |
| 3 | False `REFERENCES` fact past `infer U` | `infer U` left of a union wider than 64 members was not collected, so `U` in the true branch resolved to a module type of that name | fixed, `dcc391c` |
| 4 | Assertions dropped with no diagnostic | Calls in destructured parameter defaults, `as` clauses of mapped types, `infer` constraints, and operands of a flat union past the depth limit (63 of 81 recorded) | fixed, `dcc391c`; a type still cut at the limit is now reported |
| 5 | JSX component invocations recorded nothing, although ADR 032 requires an unresolved `CALLS` | `<View />` produced no assertion | fixed, `bc1f2e7` |
| 6 | The Stage 4 parity claim covered only `DEFINES` | The driver reads `semidx_context` by `path` | fixed, corrected above and in the capability matrix |
| 7 | Two inaccurate statements in the uncommitted documentation: the designator of `Bun.spawn` was called intact, and the size of `@types/*` was unsupported | The recorded designator is `spawn` | fixed, `d78d745` |

### Verification

| Requirement | Failure risk | Lowest sufficient level | Boundary and negative case | Evidence |
| --- | --- | --- | --- | --- |
| Directory import guard | False fact, or an importer not woken | Edit history | A manifest beside the importer and a file match beside the directory stay resolved | `a package.json in an imported TypeScript directory withholds the index module and matches a fresh index` |
| Mutable declarations | False fact, locally or through an import | Frontend integration | `f.displayName = ...` keeps the fact | `TypeScript refuses calls and extends through reassigned function and class declarations` |
| Complete call and type walks | Silent omission or a shadowed name resolving | Frontend integration | A name bound by the same pattern hides the module function; a 200-level type is reported as cut | `TypeScript records calls in destructured parameter defaults`, `TypeScript type references survive long unions, ...` |
| JSX | Silent omission, or an intrinsic element taken for a call | Frontend integration | `<div>`, `<my-tag>`, and fragments record nothing | `TypeScript records JSX component invocations as unresolved calls and skips intrinsic elements` |

- The new assertions failed on `d78d745` and passed after the fixes. Each of the
  four commits passed `zig build test` on its own.
- On `bc1f2e7`: `zig fmt --check build.zig src tests`,
  `zig build test-core -Dgrammars-dir=/nonexistent`, `zig build test` (26/26 steps),
  `zig build test-mcp`, and `zig build preview-gate` passed.
- Randomized parity over stdio: rewrite or delete one or two files of a small
  root (candidate modules, `.js` and `.d.ts` siblings, `package.json` files,
  `export *`, reassignments, and syntax errors), call `semidx_sync`, and compare
  every outgoing relationship of every TypeScript definition, looked up by
  entity id, with a fresh server. Three seeds of 60 steps on `b0fe29a` and three
  of 50 on the fixed build found no mismatch.
- On the frozen `AISymphony` archive (`1a6f308`) and on its current working copy,
  the builds before and after the fixes reported the same `CALLS` and
  `REFERENCES`: neither corpus contains an affected form.

### Assessment

Implementation: semantic correctness 2 and supported coverage 2 (tests above),
incremental equivalence 2 (edit-history test and randomized parity), failure
handling 1 (allocation failure was not re-exercised for the new walks). Fixes:
root cause 2, before and after 2, neighboring counterexample 2, positive control
2 (tests above).

Decision: **accepted** at `bc1f2e7` after one fix cycle.

### Residual Risk

- A `package.json` without `main` or `types` also withholds an index module,
  because the file is not read. This is a false negative by design.
- An assignment is matched by name in every scope, so a local variable that is
  assigned and shares a function's name withholds calls to that function.
