---
title: "Minimal TypeScript frontend progress"
doc_type: "progress_log"
lifecycle: "active"
status: "in_progress"
agent_action: "reference_for_context"
updated: "2026-12-19"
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

## Next Stage Handoff (Stage 2)

- Implement ADR 032 Rule 1 (same-file bare value `CALLS`, nested arrow/function
  closure attribution, over-approximated value bindings including inner
  `function_expression` names, `eval`/`with` refusal, and separate value vs.
  type module binding counts) and same-file Rule 3 (simple `type_identifier`
  `REFERENCES` in parameter/return annotations, `extends`, `implements`, and
  `type` alias values).
