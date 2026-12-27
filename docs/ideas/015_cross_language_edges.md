---
title: "Cross-language edges in polyglot monorepositories"
doc_type: "idea"
lifecycle: "concept"
status: "proposed"
agent_action: "use_as_input_for_future_plan_only"
updated: "2026-12-26"
summary: "Connect cross-language calls and contract boundaries in polyglot monorepositories (for example TypeScript frontend to Go or Python backend, or host-language SQL queries to database schemas) while keeping exact, unresolved, and approximate assertions distinct."
origin: "conversation"
claims: "none"
related: ["ARCHITECTURE_CONSTITUTION.md", "CORE.md", "SPEC.md", "docs/ideas/001_document_config_graph_frontend.md", "docs/adr/032_add_minimal_typescript_frontend.md", "docs/adr/034_typescript_same_class_private_this_calls.md", "docs/reports/043_focused_impact_queries_and_typescript_receiver_calls_progress.md"]
promote_when: "A real polyglot monorepo workflow is selected and at least one concrete cross-language boundary (such as OpenAPI, protobuf/gRPC, GraphQL, or FFI) demonstrates measurable impact-analysis value without blurring facts and heuristics."
---

# 015: Cross-Language Edges In Polyglot Monorepositories

## Thought

Most multi-language code indexers build isolated per-language graphs even when
several languages live in the same repository. If `semidx` can connect calls and
references across language boundaries inside a polyglot monorepo (for example,
from a TypeScript frontend to a Go or Python backend, or across native FFI
boundaries), impact analysis and navigation become substantially more useful
than single-language indexing.

## Useful Direction

Cross-language edges could connect entities across several boundary classes,
ordered from strongest to weakest evidence:

- **Direct binary or runtime bindings (FFI / ABI / VM interop):** Zig `extern`
  and C ABI declarations, JNI, Kotlin/Java JVM interop, Python C/Zig
  extensions, or Elixir NIFs where symbol names and signatures are explicit in
  source.
- **Shared IDL and schema-mediated boundaries:** protobuf/gRPC definitions,
  OpenAPI specs, GraphQL schemas, or generated client/server stubs that tie a
  caller in one language to a handler in another through an explicit contract
  entity in the repository.
- **Route and RPC string boundaries:** HTTP client calls (such as `fetch` or
  typed HTTP clients) matched to backend route handlers (such as Python or Go
  HTTP endpoints) where linkage may depend on route normalization, path
  templates, or framework conventions.
- **Database schema and host-embedded SQL boundaries:** Ordered SQL DDL
  migrations (`CREATE TABLE`, `ALTER TABLE`, triggers, and `sql`/`plpgsql`
  functions) paired with SQL queries or query builders embedded in host
  languages (such as Elixir or TypeScript), where impact questions ask which
  application callers read or write a table or invoke a database function.

## Constitutional Boundary

Cross-language edges must obey
[ARCHITECTURE_CONSTITUTION.md](../../ARCHITECTURE_CONSTITUTION.md):

- **Exact vs. approximate separation (§3):** Only links established by explicit
  language/ABI bindings or exact contract-to-binding resolution may be recorded
  as facts. Heuristic URL, route-string, or naming-convention matches must
  remain explicitly approximate assertions with producer provenance and never
  present as established facts.
- **Shared core and subsidiarity (§6, [SPEC.md](../../SPEC.md)):** Frontends
  must keep language-specific semantics in extensions rather than flattening
  them. Cross-language link kinds should start as declared extension/contract
  mappings before considering any shared-core addition under
  [CORE.md](../../CORE.md).
- **Incremental maintenance (§5):** Edits to a client, a server handler, or a
  shared schema/IDL file must invalidate and recompute only the affected
  cross-language region while preserving consistent snapshot reads.
- **Local operation (§8):** Cross-language resolution must work locally over the
  working copy without requiring a running backend service or network calls.

## Current Reality And Not Yet Decided

- The current preview slice covers Java, Clojure, Zig, Python, Elixir, Kotlin,
  Swift, and TypeScript ([ADR 032](../adr/032_add_minimal_typescript_frontend.md)/[Plan 039](../plans/039_minimal_typescript_frontend.md)
  and [ADR 034](../adr/034_typescript_same_class_private_this_calls.md)/[Plan 043](../plans/043_focused_impact_queries_and_typescript_receiver_calls.md),
  both completed); Go does not exist yet. JVM interop (Java/Kotlin/Clojure) or
  Zig/C FFI could still be evaluated earlier than TS-to-backend HTTP boundaries.
- **Leading pilot candidate (`AISymphony` `backlogChanged`, 2026-12-26):**
  The `C4` cross-language boundary observed in
  [Plan 043](../reports/043_focused_impact_queries_and_typescript_receiver_calls_progress.md)
  (Elixir stdout JSON emission in `lib/ai_symphony/backlog/graph.ex` →
  TypeScript handler in `vscode/src/extension.ts` → `registerBacklog` in
  `vscode/src/backlog.ts`) is the leading candidate for a separate Idea 015
  pilot. Its evaluation target is whether one query can establish the sender,
  transport, and receiver, reducing manual reads from two to zero while
  preserving accuracy (explicit exact vs. approximate provenance and zero false
  facts) and fresh-index parity after edits.
  [Plan 017](../plans/017_adoption_baseline_and_priority_selection.md) is
  resumed as the next priority, and this pilot stays separate.
- **Standalone SQL frontend is intentionally deferred here (2026-12-19):**
  Evaluating a polyglot Elixir + TypeScript + PostgreSQL/ParadeDB repository
  (`AISymphony`) showed that indexing `.sql` migration files in isolation gives
  poor exact-graph leverage at high semantic cost: DDL migrations mutate tables
  imperatively across ordered files and string-quoted `$$ ... $$` `plpgsql`
  bodies (while repository-wide table/column name matching is forbidden by
  [ADR 003](../adr/003_reject_name_match_assertions.md)), and callers in Elixir
  or TypeScript reference tables inside SQL string literals rather than `.sql`
  imports. SQL should enter only together with an explicit schema-catalog and
  host-query boundary model under this idea, keeping exact schema bindings
  distinct from approximate query-string matches.
- Which boundary family gives the highest signal-to-noise ratio first:
  same-runtime interop (JVM or C/Zig FFI), explicit IDL/OpenAPI contracts, or
  framework-specific HTTP routes.
- Whether shared contract artifacts (OpenAPI YAML, `.proto`, GraphQL SDL)
  should be indexed as first-class semantic entities (overlapping with
  [Idea 001](001_document_config_graph_frontend.md)) so cross-language edges
  pass through contract nodes rather than jumping directly between languages.
- How cross-language edges should surface in MCP impact queries so consumers
  immediately distinguish exact contract edges from approximate route matches.

## Promotion Criteria

Turn this idea into an ADR or staged plan only when:

1. A concrete polyglot repository and impact-analysis question are chosen as
   evidence (for example, tracing a backend handler or schema change back to
   callers in another language).
2. At least one boundary mechanism has an explicit exactness specification
   distinguishing facts, unresolved assertions, and approximate assertions.
3. Incremental invalidation across the boundary is defined and testable on a
   minimal fixture pair.
