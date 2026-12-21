---
title: "Architecture review of semidx vertical slice and consumer boundaries"
doc_type: "review"
lifecycle: "completed"
status: "final"
agent_action: "historical_reference_only"
updated: "2026-12-09"
---

# 039 Architecture Review Of semidx Vertical Slice And Consumer Boundaries

Reviewed revision `f414ecc` (`dev`). Scope: structural boundaries across
`src/core/`, `src/frontends/`, `src/root.zig`, `src/mcp/`, repository hooks,
and operational documentation ([MEMORY.md](../../MEMORY.md),
[ADR 030](../adr/030_on_demand_language_packages.md),
[Idea 002](../ideas/002_wasm_language_frontends.md)).

Mode: evidence-first architectural review with refactoring directions. No code
was modified. This is fix cycle 0.

## Architectural Strengths Confirmed

- **Parser-free core boundary (`src/core/`):** `src/core/` isolates the graph
  model, assertion provenance, resolution (`fact`, `unresolved`, `approximate`),
  freshness (`pending`, `current`, `stale`), and reconciliation with no parser
  dependency (`zig build test-core` runs without tree-sitter grammars).
- **Write/read separation (`Graph` vs `Snapshot`):** consumers observe only
  immutable published snapshots with derived CSR read indexes
  ([src/core/graph.zig](../../src/core/graph.zig#L1-L5),
  [src/core/relationship_index.zig](../../src/core/relationship_index.zig)), and
  graph-reading MCP tools fail closed against working-copy drift
  ([ADR 014](../adr/014_distinguish_snapshot_analysis_from_working_copy_sync.md)).
- **Engineering harness discipline:** strict 200-line `RULES.md` kernel,
  single-owner policies under `docs/agent-policy/`, cryptographic constitution
  freeze enforcement, and `zig build preview-gate` with refresh allocation
  failure injection.

## Findings

### 1. [High] Central language switchboard couples `Analyzer`, `Index`, and `Upkeep` to every language

- **Principle:** OCP / SRP
- **Status:** Open
- **Evidence:**
  - [src/frontends/root.zig](../../src/frontends/root.zig#L63-L156) (6,255 lines)
    holds 8 concrete per-language state structs directly on `Analyzer`
    (`java_packages`, `java_members`, `elixir_modules`, `python_modules`,
    `kotlin_scope`, `swift_modules`, `clojure_resources`, `zig_imports`), hardcodes
    `kotlin_closed_roots` and `clojure_closed_root` in `initWithClosedRoots`, and
    dispatches through a 7-arm `switch (language)` in `analyze`
    ([L228-L311](../../src/frontends/root.zig#L228-L311)) and `indexUnit`
    ([L541-L546](../../src/frontends/root.zig#L541-L546)).
  - [src/root.zig](../../src/root.zig#L78-L241) (1,495 lines) reaches directly
    into `kotlin_scope`, `clojure_resources`, `elixir_shape_before`,
    `kotlin_shape_before`, and `hint_shape_before` inside `Index` and `Upkeep`.
  - [src/mcp/root.zig](../../src/mcp/root.zig#L36-L167) repeats explicit
    `kotlin_closed_roots` and `clojure_closed_root` plumbing and validation.
- **Why it matters:** Every new language (e.g., C#, TypeScript, Rust) or new
  language-specific scope/closed-root option forces edits across four central
  orchestrator files (`frontends/root.zig`, `root.zig`, `mcp/root.zig`,
  `mcp/main.zig`) and increases cross-language regression risk. This directly
  impedes [ADR 030](../adr/030_on_demand_language_packages.md) (on-demand
  analyzer packages) and [Idea 002](../ideas/002_wasm_language_frontends.md).
- **Recommended direction:** Extract a narrow `LanguagePlugin` / `LanguageState`
  boundary (`prepareContext`, `postReconcile`, `captureUpkeepAspects`,
  `closedRootState`, `deinit`) registered per language so `Analyzer`, `Index`,
  and `Upkeep` iterate uniform plugin slots instead of concrete language fields.
- **Confidence:** High

### 2. [High] In-memory-only graph with full-graph `publish()` and monotonic string/unit retention

- **Principle:** Cross-cutting (scalability & operability)
- **Status:** Open
- **Evidence:**
  - [MEMORY.md](../../MEMORY.md#L96-L98): "`publish` still walks the graph and
    is acceptable for edit batches, not for per-query publication."
  - [MEMORY.md](../../MEMORY.md#L225): no persistence and no file watching.
  - [MEMORY.md](../../MEMORY.md#L300-L303): "unit ids and interned strings are
    not reclaimed while the graph lives."
  - [src/core/graph.zig](../../src/core/graph.zig#L62-L64): removed
    `SourceUnitRecord` entries remain in `Graph.units` for the lifetime of the
    process.
- **Why it matters:** On large or polyglot repositories, every MCP process
  restart pays a full cold scan + parse + reconcile cost, while long-lived local
  sessions accumulate uncollected `StringPool` / unit memory and pay O(graph)
  publication overhead on single-file edits.
- **Recommended direction:**
  1. Introduce an optional local on-disk snapshot/index cache keyed by
     `semidx-source-state-v2` plus binary/grammar version so cold restarts avoid
     full re-indexing when the working copy is unchanged.
  2. Move toward incremental or segmented CSR snapshot publication (and bounded
     `StringPool` compaction on rebuild/threshold) once external-scale profiling
     ([Idea 016](../ideas/016_native_speed_memory_and_footprint_benchmarks.md))
     identifies the dominant bottleneck.
- **Confidence:** High

### 3. [Medium] MCP server couples stdio transport, CLI config validation, and query/projection engine

- **Principle:** SRP / ISP
- **Status:** Open
- **Evidence:**
  - [src/mcp/root.zig](../../src/mcp/root.zig) (3,743 lines) and
    [src/mcp/tools.zig](../../src/mcp/tools.zig) (2,980 lines) together account
    for 6,723 lines (>11% of `src/`).
  - `Server.init` ([src/mcp/root.zig](../../src/mcp/root.zig#L123-L200)) mixes
    closed-root filesystem checks, initial repository scan/publish, cursor-key
    randomness, and Jev HTTP provider construction alongside JSON-RPC framing
    and response-budget projection.
- **Why it matters:** Introducing a second consumer surface (a stable CLI JSON
  contract, an IDE/LSP bridge, or a shared local daemon serving multiple
  concurrent agent sessions over one in-memory graph) would either duplicate
  query/budget/pagination/call-path logic or pull in MCP stdio assumptions.
- **Recommended direction:** Split a transport-agnostic `src/query/` consumer
  layer (snapshot queries, response-byte budgets, cursor authentication,
  `call_path`) from `src/mcp/` (strictly JSON-RPC/stdio framing and MCP tool
  schemas).
- **Confidence:** High

### 4. [Medium] Polyglot application gaps: Kotlin/Swift call coverage, build descriptors, and cross-language edges

- **Principle:** Cross-cutting (product adoption fit)
- **Status:** Open (partially tracked in existing follow-ups and ideas)
- **Evidence:**
  - [MEMORY.md](../../MEMORY.md#L240-L248): Kotlin has no call facts for calls
    with arguments, lambdas, or extensions
    ([Follow-up 024](../followups/024_kotlin_package_and_receiver_coverage.md));
    Swift has no `enum`/`actor`, top-level, receiver, protocol, or cross-target
    calls ([Follow-up 026](../followups/026_swift_module_and_extension_resolution.md));
    Java/Kotlin/Clojure do not read build descriptors (`build.gradle.kts`,
    `pom.xml`, `deps.edn`), requiring manual `--*-closed-root` flags.
  - No cross-language edges exist yet
    ([Idea 015](../ideas/015_cross_language_edges.md)).
- **Why it matters:** On real polyglot mobile+backend repositories (e.g.,
  Kotlin + Swift + Clojure + Python), `semidx` gives strong Python Level 4
  answers and reliable file/definition orientation, but impact tracing breaks at
  `unresolved` for ordinary Kotlin calls with arguments and across client/server
  contract boundaries.
- **Recommended direction:** Prioritize Kotlin argument-bearing calls and
  declarative build-root discovery (`build.gradle.kts` / `deps.edn` /
  `Package.swift`) ahead of adding further shallow language frontends, so real
  application call graphs close without manual flag tuning.
- **Confidence:** High

### 5. [Low] Minor harness and memory drift inside `semidx`

- **Principle:** Process / hygiene
- **Status:** Open
- **Evidence:**
  - [scripts/install-git-hooks.sh](../../scripts/install-git-hooks.sh#L10) runs
    `chmod +x` on five check scripts but omits
    `scripts/check-register-status.sh`, even though
    [scripts/git-hooks/pre-push](../../scripts/git-hooks/pre-push#L33) invokes
    it.
  - [scripts/git-hooks/pre-push](../../scripts/git-hooks/pre-push#L7-L13) still
    contains the inert Clojure `docs/code-context.md` / `deps.edn` block
    (already noted as pending removal in [MEMORY.md](../../MEMORY.md#L340-L341)).
  - [MEMORY.md](../../MEMORY.md#L346-L347) lists `(current: v0.1.0-preview.4)`
    under Current Evidence Pointers, while
    [MEMORY.md](../../MEMORY.md#L218-L221) records `0.1.0-preview.5` as
    published.
- **Why it matters:** Missing `chmod +x` in the hook installer can break
  `pre-push` on fresh checkouts or non-executable clones; stale preview pointers
  cause agent confusion.
- **Recommended direction:** Fix all three in one small hygiene commit.
- **Confidence:** High

## Lowest-Risk Refactoring Sequence

1. **Hygiene quick win (Finding 5):** add `scripts/check-register-status.sh` to
   `scripts/install-git-hooks.sh`, remove the dead `docs/code-context.md` block
   from `scripts/git-hooks/pre-push`, and update `MEMORY.md`'s current release
   pointer to `v0.1.0-preview.5`.
2. **Isolate consumer query seam (Finding 3):** extract snapshot query, budget,
   cursor, and `call_path` helpers out of `src/mcp/` into a transport-neutral
   module while keeping `zig build test-mcp` and `zig build preview-gate` green.
3. **Introduce uniform `LanguagePlugin` seam before ADR 030 (Finding 1):** wrap
   one existing frontend's state and `Upkeep` hooks (e.g., Clojure or Kotlin)
   behind a plugin interface without changing behavior, then migrate the
   remaining frontends incrementally.
4. **Profile and add local cache / incremental publish (Finding 2):** measure
   cold-start and edit-publish budgets under
   [Idea 016](../ideas/016_native_speed_memory_and_footprint_benchmarks.md)
   before committing to a persistence format in `SPEC.md`.
5. **Deepen polyglot mobile/backend coverage (Finding 4):** schedule Kotlin
   argument-bearing calls ([Follow-up 024](../followups/024_kotlin_package_and_receiver_coverage.md))
   and declarative root discovery ahead of adding new shallow frontends.
