---
title: "Cross-language edges in polyglot monorepositories"
doc_type: "idea"
lifecycle: "concept"
status: "proposed"
agent_action: "use_as_input_for_future_plan_only"
updated: "2026-12-07"
summary: "Connect cross-language calls and contract boundaries in polyglot monorepositories (for example TypeScript frontend to Go or Python backend) while keeping exact, unresolved, and approximate assertions distinct."
origin: "conversation"
claims: "none"
related: ["ARCHITECTURE_CONSTITUTION.md", "CORE.md", "SPEC.md", "docs/ideas/001_document_config_graph_frontend.md"]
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
  and Swift; TypeScript and Go frontends do not exist yet. JVM interop
  (Java/Kotlin/Clojure) or Zig/C FFI could be evaluated earlier than TS-to-Go.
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
