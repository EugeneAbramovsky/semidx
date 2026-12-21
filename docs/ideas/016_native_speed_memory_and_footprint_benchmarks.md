---
title: "Native Zig speed, memory, cold-start, and binary-size budgets and benchmarks"
doc_type: "idea"
lifecycle: "concept"
status: "proposed"
agent_action: "use_as_input_for_future_plan_only"
updated: "2026-12-07"
summary: "Turn Zig's native execution into a measurable product advantage over Python/embedded-DB and Rust code-graph tools through explicit cold-start, binary-size, peak-RSS, and indexing-latency budgets plus reproducible comparative benchmarks."
origin: "conversation"
claims: "unchecked"
claims_as_of: "2026-12-07"
related: ["docs/ideas/005_physical_performance_headroom.md", "docs/ideas/015_cross_language_edges.md", "docs/design/001_project_roadmap.md", "docs/adr/001_choose_zig_implementation_language.md", "docs/plans/017_adoption_baseline_and_priority_selection.md"]
promote_when: "Baseline measurements on a pinned external repository quantify cold start, binary size, cold index time, peak RSS, and single-edit publish latency, and justify turning explicit budgets and a comparative benchmark suite into a plan."
---

# 016: Native Zig Speed, Memory, Cold-Start, And Binary-Size Budgets And Benchmarks

## Thought

Choosing Zig ([ADR 001](../adr/001_choose_zig_implementation_language.md))
should become an explicit, measurable product advantage alongside exact
cross-language graphs ([Idea 015](015_cross_language_edges.md)), not only an
internal implementation choice.

In particular, a native Zig indexer and graph engine can target dramatically
lower memory usage and faster parsing/traversal than Python-based code-graph
tools (where an embedded graph database such as KuzuDB may reserve large buffer
pools by default), while also competing with Rust-based code-indexing binaries
on cold-start latency and release binary size.

## Relationship To Idea 005

[Idea 005](005_physical_performance_headroom.md) covers the internal Zig
optimization candidates (parallel frontend parsing, incremental snapshot
publication, compact `u32` string-pool assertion layouts, cheaper working-copy
sync, and keyed unit lookup). This idea covers the product-facing half:
defining explicit operational budgets and a reproducible benchmark harness so
speed, memory, cold start, and binary footprint are measured, defended against
regressions, and verified before being cited externally.

## Target Metrics To Measure And Budget

A future benchmark and budget plan should track five concrete numbers on pinned
local repositories (including polyglot monorepos once applicable):

- **Release binary size:** stripped single-binary footprint on supported
  targets.
- **Cold-start latency:** time from process launch (`semidx-mcp`) to first
  ready stdio response.
- **Cold indexing time:** wall time split into scan, parse, integrate, and
  publish.
- **Peak RSS and steady-state memory:** peak memory during cold indexing and
  retained memory across repeated edit/publish cycles.
- **Incremental edit latency:** time from a single-file working-copy edit to a
  consistent updated query response.

## Comparative Benchmark Discipline

- External claims about other tools — including Python/KuzuDB buffer-pool
  defaults (such as `codegraphcontext`) and Rust release binaries (such as
  `codemap`) — remain **unchecked** until measured reproducibly on the same
  machine, pinned repository commit, and documented task set.
- Benchmarks must never compare a fast approximate or text-only tool against
  exact graph indexing without stating what semantic guarantees each tool
  provides.
- All measurements run locally without adding network dependencies to ordinary
  build or test lanes.

## Constitutional Boundary

Performance and footprint work must never compromise
[ARCHITECTURE_CONSTITUTION.md](../../ARCHITECTURE_CONSTITUTION.md):

- No optimization may blur facts, unresolved assertions, and approximate
  assertions (§3) or weaken consistent snapshot observation (§5).
- Fast shortcuts that weaken working-copy sync guarantees (such as metadata
  prefiltering noted in [Idea 005](005_physical_performance_headroom.md))
  require an explicit ADR rather than an implicit optimization.

## Promotion Criteria

Turn this idea into a plan when:

1. Baseline measurements from `semidx` exist on at least one pinned external
   repository for binary size, cold start, cold index time, peak RSS, and
   single-edit latency.
2. Concrete target budgets and regression thresholds are proposed from those
   baselines rather than guessed upfront.
3. Any external comparison names exact tool versions, pinned commits, hardware,
   commands, and semantic-coverage caveats.
