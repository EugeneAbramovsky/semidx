---
title: "Discover and activate language analyzer packages on demand"
doc_type: "adr"
lifecycle: "active"
status: "proposed"
agent_action: "reference_for_context"
updated: "2026-12-06"
---

# 030 Discover And Activate Language Analyzer Packages On Demand

## Context

Source discovery recognizes languages from a compiled extension table. The
standard build compiles the Tree-sitter grammar and frontend for every supported
language into the same distribution. A subsequent sync can index a newly added
file of a built-in language. A language that has no entry in discovery is outside
the source inventory. The desired workflow discovers a language even when its
analyzer is absent, offers the matching package, and starts indexing its files in
the same MCP process once the operator approves and installs it.
[ADR 002](002_local_tree_sitter_parser_dependency.md) ·
[ADR 014](014_distinguish_snapshot_analysis_from_working_copy_sync.md)

## Proposed Decision

Separate language recognition from analyzer availability. Ship a local catalog
of recognized languages and eligible first-party packages with the host release.
Source discovery and sync use local inputs. Report missing or incompatible
packages through MCP and the CLI, with package purpose, version, and an explicit
installation action. Install a verified local archive, or acquire the selected
artifact after operator approval for its destination and package selection.
Release metadata supplies platform, compatibility, and integrity information.
Project files are input to discovery, never authority for a package URL or an
executable. A previously installed package can be used offline.

Distribute each external analyzer as a grammar and frontend in a local worker.
Launch it when an eligible project has files to analyze. Reuse the existing
frontend semantics and accept its bounded results through a versioned private
protocol. The host supplies source bytes and scoped context, validates frontend
batches and dependencies, allocates graph IDs, and publishes the result through
the existing index. Activation is an analysis configuration change and schedules
affected units even when their source bytes have not changed. Package metadata
and frontend protocol versions are separate from `source_state_id`.

Keep the current bundled distribution for compatibility. Qualify Clojure as the
first optional analyzer in a separate distribution built from the same release.
[ADR 002](002_local_tree_sitter_parser_dependency.md) continues to govern local
parser inputs for both distributions. [ADR 029](029_clojure_tools_with_optional_local_packages.md)
concerns Clojure runtime and development tools. Those archives can reuse the
package installation boundary and have their own capability and execution gates.

## Rationale And Verification

A grammar-only package can parse files, while exact program relationships
require the frontend and its context. A worker offers a bounded failure boundary
and avoids exposing Zig memory layout as a package ABI. The host pays for IPC
and must validate results, so the first release pins host and worker versions
and reuses the existing frontend batch and dependency model. The existing
bundled path provides a reference for equivalence and performance measurement.
[Plan 036](../plans/036_on_demand_language_analyzer_packages.md) owns those proofs.

| Constitution §11 question | Decision |
| --- | --- |
| Graph authority | The worker acts as a language frontend. The host validates and publishes its batch. Graph queries read published assertions. |
| Entity nodes | The host creates source containers from discovery. Frontends contribute program entities through the existing batch model. |
| Knowledge categories | Missing or failed analyzers report unavailable analysis. Supported frontends still attribute and distinguish established, unresolved and approximate assertions. |
| Identity | Package IDs and worker handles identify implementation artifacts. Existing source and semantic correspondence rules govern entity identity. |
| Incrementality | The host reanalyzes affected language units and dependent readers when the active producer changes. It publishes one consistent snapshot through normal synchronization. |
| Language meaning | The frontend owns language-specific rules and evidence. The host retains the common batch model and existing language-specific context and invalidation policy. |
| Consumer independence | CLI and MCP present package discovery and approval. Source discovery, frontend execution and index publication are shared below those interfaces. |
| Local operation | Discovery, activation from an installed package, indexing and graph queries run locally. Optional acquisition is operator-approved and sends the package selection to the approved release source. Local archives support offline installation. |
