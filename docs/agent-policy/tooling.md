---
title: "Tooling Policy"
doc_type: "policy"
lifecycle: "active"
status: "active"
agent_action: "reference_for_context"
updated: "2026-12-23"
---

# Tooling Policy

How agents retrieve, read, and edit code in this repository. `RULES.md` owns the
always-loaded summary and points here.

## Scope Of The MCP Sections

The MCP sections below describe repository-development tooling available to
agents today. This repository's `.mcp.json` registers the experimental local
`semidx-mcp` preview
([ADR 005](../adr/005_add_zig_frontend_and_local_mcp_preview.md)) in its released
build, as the next section requires. It is a local consumer over published graph
snapshots, not a public semantic contract.

The tool names, wire shapes, and error codes below describe the preview as it
currently behaves. They do not define or constrain the future stable public API,
which is an open requirement owned by [SPEC.md](../../SPEC.md).

## Which semidx-mcp Agents Run

- Agents run the released `semidx-mcp`, installed by Homebrew or npm, in every
  repository: `scripts/semidx-mcp.sh` runs that installed release by default
  (keeping `--installed` as a compatibility alias). A build in progress must
  not answer an agent's ordinary work, and a release keeps its update notices.
- `scripts/semidx-mcp.sh` fails when no release is installed and never falls
  back to `zig-out`; install the release rather than pointing `semidx` at
  `zig-out`.
- To try an unreleased change in a live agent on this repository, register the
  source build as a second server named `semidx-dev`
  (`scripts/semidx-mcp.sh --dev`, after `zig build`), name the change it
  verifies in that change's progress log, and remove `semidx-dev` when the
  check is done. `--dev` refuses to target any repository other than this
  `semidx` checkout. `semidx_health` of each server reports its
  `product_version` and the file it runs.

## MCP-First Workflow

- If the `semidx` MCP server is available, do not begin codebase exploration with
  directory listing, wildcard search, grep, broad file reads, or shell crawling.
- Use MCP before manual file crawling. When implementation work requires reading
  code before edits, use semidx retrieval first.
- First-pass flow is strict:
  1. `semidx_sync`, first, every session and after every edit — every other
     graph-reading tool below fails closed (`isError: true`, no graph data)
     instead of answering when the working copy does not match the published
     snapshot, so skipping this call does not skip the check, it only means
     finding out from a tool error instead
     ([ADR 014](../adr/014_distinguish_snapshot_analysis_from_working_copy_sync.md)).
     `semidx_sync` and every call after it are dependent calls: never launch
     them in parallel.
  2. `semidx_health`, only when a diagnostic summary is useful
  3. `semidx_outline` (repeat with a directory `path_prefix` to descend)
  4. `semidx_repo_map` with the `path_prefix` of one directory or file
  5. `semidx_find_definitions`
  6. `semidx_references` or `semidx_context`
  7. `semidx_sync` again after edits (`semidx_refresh` remains a compatible
     alias over the same operation)
- A successful `semidx_sync` is not a reason to switch to filesystem browsing.
  Continue with `semidx_outline`, a scoped `semidx_repo_map`, and graph-backed
  lookup.
- When a result is cut, follow its `narrowing_hints` before raising limits or
  walking `next_cursor` pages.
- Use `semidx_context` to read the focused graph neighborhood before patching
  source files.
- Use manual file reads only as a fallback when semidx MCP fails, when the target
  is outside indexed source files, or when exact patch-safe line context is still
  needed after MCP retrieval.
- Do not silently fall back to manual inspection if MCP fails. State that MCP
  failed, then continue manually if needed.

## MCP Query And Wire Shape

- The configured server is `semidx` and exposes:
  `semidx_sync` (the recommended first call), `semidx_health`,
  `semidx_outline`, `semidx_repo_map`, `semidx_find_definitions`,
  `semidx_references`, `semidx_context`, `semidx_refresh` (a
  compatibility alias sharing `semidx_sync`'s coordinator and result shape), and
  `semidx_call_path` (one shortest chain of established calls between two
  definitions looked up in the same snapshot;
  [Call Paths](../mcp/local_preview.md#call-paths)).
- The server indexes one root at startup. In this repository `.mcp.json` passes
  the repository root explicitly. For other repositories, register
  `scripts/semidx-mcp.sh` with that repository's absolute path as `--root` in a
  project-scoped config, or without `--root` in a global config whose client
  spawns `stdio` servers in the active workspace directory (such as
  Antigravity's `~/.gemini/config/mcp_config.json`), so it indexes the Git root
  of the active workspace instead of pinning one repository globally.
- Prefer `semidx_context` for focused orientation around an entity, name, or
  path. It returns graph values, diagnostics, freshness, and relationship
  context, not source bodies.
- Entity ids are process-local. After reconnecting or restarting the MCP server,
  look up targets again by name/path before using an old id.
- Source text is off by default. Do not add `--allow-evidence-text` unless the
  task explicitly needs recorded evidence text and the user has opted in.

## MCP Failure Protocol

- Treat parser or analysis diagnostics from `semidx_health` and
  `semidx_context` as part of the answer, not as noise to hide.
- Treat missing, unresolved, unsupported, stale, approximate, and unavailable
  results as distinct outcomes. Do not convert one into another in prose.
- Use `semidx_sync` after edits before trusting later graph answers
  (`semidx_refresh` remains a compatible alias).
- If MCP returns an error or timeout after two attempts, say
  `SCI MCP unavailable, switching to manual` and proceed with filesystem tools.

## Preferred Tool Boundaries

- Use semidx MCP for high-level project mapping, code retrieval, dependency
  context, impact analysis, and staged context expansion.
- Once relevant context is resolved, prefer a structure-aware editing or
  REPL/eval tool for the active implementation language when one is configured
  for this repository; fall back to generic file edits otherwise.
- Use semidx for retrieval only. It is not a replacement for a REPL, a
  formatter, or a file reader.

## Code Reading Rules

Choose the reading tool by the question being answered, not by file type. semidx
and a language-specific reader answer different questions and do not compete:
semidx finds which code matters, a language-specific reader shows a file that has
already been identified.

| Question | Tool |
| --- | --- |
| Which code is relevant? Who calls this? What is the nearby graph context? | semidx (`semidx_context`, `semidx_references`) — always first |
| What is the shape of one already-identified file? | A structure-aware reader for the active language (collapsed view), if one is configured |
| Which exact lines am I about to patch? | `Read` with `offset`/`limit` |
| What is the body of one symbol already located? | `Read` with `offset`/`limit` on the known file |

- **A language-specific reader never substitutes for the first semidx call.** If
  it is not yet known which file is needed, that is semidx's job. Opening files
  one after another to get oriented is prohibited, however cheap each individual
  read looks. This is the failure mode semidx exists to prevent.
- Do not route narrow source reads through semidx. The local preview deliberately
  returns graph context, paths, ranges, and diagnostics rather than source
  bodies by default. Use `Read` with `offset`/`limit` for exact patch context
  after semidx has located the relevant entity or file.
- Prefer a language-specific structure-aware reader over a full `Read` when
  orienting inside a single large known file: a collapsed, structure-aware view
  costs less than dumping the whole file and is more reliable than guessing line
  ranges.
- Language-specific MCP tools are commonly path-contained to the repository root
  or a configured directory set. When a target lies outside that set, fall back
  to `Read` plus whatever verification probe applies to that language.
- No hook enforces any of this. The `semidx-first` guard matches only `Grep`,
  `Glob`, and `Bash`, and has no visibility into MCP tool calls. These rules hold
  by discipline alone.

## Editing Rules

Choose the editing tool by the risk of the edit, not by file extension. Every
edit carries a required safety step. The safety step is not optional.

| Situation | Tool | Required follow-up |
| --- | --- | --- |
| New file written in full | `Write` or heredoc | Compile/typecheck/lint probe for the language, or a read-back check for non-code files |
| Structural edit to a whole function or definition | A structure-aware editor for the active language, when one is configured | Confirm the returned diff |
| Narrow edit inside a large existing file | `Edit` | Compile/typecheck/lint probe |
| Markdown, scripts, and other non-code files | `Edit` | Normal review |

- **A verification probe after any code edit is mandatory, not advisory.** For
  Zig, the probe is the build; the Zig addendum below names which command for
  which edit.
- Prefer a structure-aware editor whenever one is configured for the active
  language and the unit of change is a whole function or definition — such tools
  typically validate syntax on the way in, so a rewrite cannot land unbalanced or
  malformed.
- Keep patches scoped to one logical unit (function, definition, form) where
  possible, and avoid large rewrites of deeply nested code when a narrower edit
  will work.
- The Zig addendum below names the probe commands for the implementation
  language. Add a comparable addendum when another language enters the build.

## Runtime Budget For Repository Tooling

The core build uses the pinned Zig toolchain. The full build also uses the
local parser inputs in [ADR 002](../adr/002_local_tree_sitter_parser_dependency.md).
Network access is limited to explicit dependency setup.

| Class | What it is | What it may require |
| --- | --- | --- |
| Guards and launchers | Run by git hooks, by build lanes, or in the daily loop — `check-*.sh`, `semidx-mcp.sh`, `install-git-hooks.sh` | POSIX `sh`. A hook that cannot start is a hook that is not there |
| Environment setup | Run once to prepare a machine — `setup-*.sh` | External tools and the network, named in the script and failing loudly when absent |
| Developer tools | Inspection and measurement commands — `semidx-dev`, `semidx-claim-sample`, `semidx-designator-shape`, `semidx-java-coverage`, `semidx-method-eval`, `semidx-call-path-measure`, `semidx-adoption-measure` | Zig, built by `zig build` as its own step that no lane depends on |

**A developer tool is written in Zig.** The toolchain is already required, the
formatter and compiler check it like any other source, and it can read the graph
directly instead of re-deriving what the project already knows. Another language
buys speed of writing and charges everyone who runs it; that is not a trade this
project makes for its own tools.

Introducing a language or runtime beyond `sh` and Zig is a decision, and it is
recorded where policy requires decisions to be recorded. "It was faster to
write" is a reason, not a decision, and it does not survive the next person
asking why the file is in that language.

Two rules hold whatever the language:

- **Nothing that gates work may depend on a developer tool.** No build lane, git
  hook, `.mcp.json` entry, or build prerequisite names it. Verify that rather
  than assume it.
- **A tool is never the only copy of its procedure.** What it does is written
  out in the document that owns the measurement, in enough detail to be
  reimplemented without reading the source. A procedure that lives only in one
  implementation is lost when that implementation is not kept — which is what
  [Follow-up 017](../followups/017_plan_012_external_evidence_reproducibility.md)
  records happening twice.

## Zig Addendum

The implementation language is Zig
([ADR 001](../adr/001_choose_zig_implementation_language.md)).

[`.zigversion`](../../.zigversion) records the exact target toolchain.
The manifest minimum must agree. Check source, scripts, examples, and tests
against that compiler and its standard library.

| Need | What to use |
| --- | --- |
| Verify the selected toolchain | `./scripts/check-zig-version.sh` verifies the exact version and manifest agreement. |
| Probe after a shared-core edit | `zig build test-core` — compiles and runs `src/core/` alone, with no parser dependency, so it is the fastest signal. |
| Probe after any other code edit | `zig build test` — the full lane. Required before committing a change to a frontend, the adapter, `build.zig`, or a fixture. |
| Syntax and formatting check | `zig fmt --check build.zig src tests`; drop `--check` to fix. |
| Structure-aware editor | None is configured for Zig. Use `Read` with `offset`/`limit` to see the exact lines, then `Edit`. |
| REPL or eval | Zig has none. The equivalent smoke check is `zig build run -- <source files>`, which indexes the named files and prints a graph summary. |

- The probe after a Zig edit is required, not optional. A compile error is cheap
  to find now and expensive to leave.
- When using external examples or documentation for Zig APIs, verify the API
  against the compiler selected by `.zigversion`.
- `zig build` fails loudly when the tree-sitter prerequisites are missing and
  names both override flags. Do not work around that message by editing
  `build.zig`; run `./scripts/setup-tree-sitter-grammars.sh` or point the flags
  at the right paths.

### Upgrading Zig

1. Record a baseline on the old compiler and read the target release notes for
   source, standard-library, build, and behavior changes. Validate the selected
   official toolchain and update `.zigversion`, the manifest, and the pinned
   Linux digests in `scripts/setup-linux-ci.sh` together.
2. Check the pinned [binding generator](../../scripts/tree-sitter-translate-c.rev)
   against the new compiler. A new revision needs its own source archive and
   digest ([ADR 039](../adr/039_keep_a_copy_of_the_binding_generator_sources.md)).
   Run the setup script with the new compiler.
   Apply [ADR 002](../adr/002_local_tree_sitter_parser_dependency.md) when
   touching parser inputs. Check the effective header and linked archive paths
   and expect an incomplete explicit prefix to fail.
3. Run the version guard, the parser-free core lane, the full lane with a cold
   build cache and no network, the MCP stdio lane, and the preview gate. Compile
   the default install and any developer targets with migrated code. Check
   formatting and the release optimization lane. Record the compiler, runtime,
   platform and evidence in the migration report.
4. Update live setup references and `MEMORY.md`. Keep historical reports and
   release notes tied to the toolchains on which they were produced.

## Clojure REPL Workflow

Use a local REPL when editing, debugging, or verifying Clojure code, or when
working on the behavior of the Clojure frontend and its fixtures.

1. **Find an existing session first.** Check the available REPL connections
   and the project's configured endpoint or `.nrepl-port` when present.
   Confirm that a candidate session is running before relying on it.
2. **Check which code it has loaded.** Verify the project, working copy, and
   classpath. Use read-only inspection of the relevant namespaces and their
   source origins to check that the loaded code matches the task's inputs.
   Reuse a matching session.
3. **Start a task-owned REPL when needed.** If there is no matching session,
   start one locally with the project's or fixture's classpath and runtime,
   then load the code under work. Track the session or process you start.
   In either session, evaluate the relevant forms and run focused checks
   against the observed behavior. Report any tooling blocker and the behavior
   it leaves unverified.
4. **Clean up after the task.** Disconnect from a reused session. Stop any
   REPL started for this task and verify it exited, including after a failed
   probe. Leave other sessions running.

## Elixir Frontend Addendum

The Elixir frontend (`src/frontends/elixir.zig`) pins its `Kernel`, `ExUnit`,
and OTP `use` tables to **Elixir 1.20.5** (`pinned_elixir_version = "1.20.5"`,
verified on OTP 28). Elixir is not a build prerequisite for `semidx`: building,
indexing, and querying stay strictly local and network-free.

- **Upstream release check:** Whenever planning or modifying Elixir frontend
  coverage, refreshing pinned stdlib/`use` tables, or citing the current Elixir
  version, verify the latest official Elixir release against
  `https://github.com/elixir-lang/elixir/releases` (for example with
  `./scripts/check-elixir-release.sh --latest` or a web/GitHub release lookup)
  instead of relying on memory.
- Run `./scripts/check-elixir-release.sh` (offline) to print the repository's
  `pinned_elixir_version` alongside any local `elixir` binary on `PATH`. Never
  wire `--latest` or any network check into `zig build`, indexing, or git hooks.
- When advancing `pinned_elixir_version`, verify `Kernel.__info__(:functions)`,
  `Kernel.__info__(:macros)`, `Kernel.SpecialForms`, `ExUnit.*`, and the
  allowlisted OTP/`ExUnit.Case` `use` expansions against the actual target
  Elixir release before updating comments or tables.

## Kotlin Frontend Addendum

The [Kotlin frontend](../../src/frontends/kotlin.zig) records the compiler
release used to verify the resolution rules in
[ADR 017](../adr/017_add_minimal_kotlin_frontend.md) as `pinned_kotlin_version`.
Kotlin syntax is parsed with the separate tree-sitter grammar pin in
[`setup-tree-sitter-grammars.sh`](../../scripts/setup-tree-sitter-grammars.sh).

- Run `./scripts/check-kotlin-release.sh` offline to print the compiler pin
  and the version of any local `kotlinc` on `PATH`.
- When planning or modifying Kotlin frontend coverage, run the script with
  `--latest` or check the [stable releases](https://github.com/JetBrains/kotlin/releases/latest).
  Keep the network check outside builds, indexing, and git hooks.
- Rerun the relevant ADR 017 compiler probes against a proposed compiler
  release before advancing the pin.

## Python Frontend Addendum

The [Python frontend](../../src/frontends/python.zig) records the CPython release on
which its resolution rules were last checked as `pinned_python_version`. CPython is
not a build prerequisite. Python syntax is parsed with the separate tree-sitter
grammar pin in
[`setup-tree-sitter-grammars.sh`](../../scripts/setup-tree-sitter-grammars.sh), which
can lag behind the language.

- Run `./scripts/check-python-release.sh` offline to print the pin and the version of
  any local `python3` and `python3.X` of the pinned minor on `PATH`.
- When planning or modifying Python frontend coverage, run the script with `--latest`
  or check the [stable releases](https://www.python.org/downloads/source/). Keep the
  network check outside builds, indexing, and git hooks.
- Advance the pin only after a rerun on that exact release, with the previous minor
  version for comparison. Take the scenario tables in `tests/vertical_slice_test.zig`
  (`PythonCase`, `PythonEdit` steps, and the annotation tables). For each, write the
  files to an empty directory, run the interpreter with `-I -B` there, import the
  module, call its source function with a recording stub for each required parameter,
  and collect the functions it calls with `sys.setprofile`, the exception type, and the
  annotations where the table is about them. Every recorded target must be called, and
  both versions must agree, or the difference is a finding.
- Compile the new syntax of the release and index it. What the grammar does not parse
  has to end as `analysis_failed`, and the capability matrix names it. Check the ranges
  in `src/frontends/python_identifiers.zig` against that release's `unicodedata`.
- Record the run in the progress log of the plan that owns Python coverage.

## TypeScript Frontend Addendum

The [TypeScript frontend](../../src/frontends/typescript.zig) parses `.ts` and
`.tsx` source units through the pinned local `tree-sitter-typescript` C grammars
in [`setup-tree-sitter-grammars.sh`](../../scripts/setup-tree-sitter-grammars.sh)
([ADR 002](../adr/002_local_tree_sitter_parser_dependency.md),
[ADR 032](../adr/032_add_minimal_typescript_frontend.md)). Neither `bun`,
`node`, `tsc`, nor any npm package is a build, hook, or runtime prerequisite of
`semidx` or `semidx-mcp`: this repository carries no `package.json`,
`node_modules`, or `@types/*` dependency.

- **Role boundary (`bun check` / `tsc` vs. `semidx`):** Checking runtime and
  host-platform types (for example `bun check` with an exactly pinned
  `@types/bun`, or `tsc --noEmit`) belongs to the indexed project's own
  typecheck command. `semidx` solves a different problem: exact definition,
  reference, and `semidx_call_path` navigation across the project's own `.ts`
  and `.tsx` modules, including on a fresh checkout before `bun install` or
  `npm install` has been run.
- **Why `@types/*` and `node_modules/**/*.d.ts` are excluded from the graph:**
  Ambient type bundles (`@types/bun`, `@types/node`, DOM/Web `.d.ts` libraries)
  declare large sets of bodyless external signatures. Ingesting them would
  flood `semidx_find_definitions` and `semidx_repo_map` with runtime globals
  while adding zero project-internal call paths (calls such as
  `Bun.spawn` or `fs.readFileSync` terminate at external runtime bindings and
  remain `unresolved` with an explicit reason, matching how `semidx`
  excludes JDK `.jar` archives, Python `.venv`, and Mix `deps`).
- **Oracle-only use of `Bun` and `tsc`:** Use a local `bun` runtime / `bun check`
  (with pinned `@types/bun` where applicable) and `tsc` only as external
  design-time and verification oracles in isolated scratch probes when
  specifying or extending `frontend.typescript` rules (for example before
  admitting a future local typed-receiver rule). Record the exact `bun` and
  `tsc` versions in the owning plan's progress log, and keep all probe `.ts`
  snippets out of indexed repository paths (or embedded in Markdown evidence) so
  `semidx` never indexes synthetic probe files as project source.
