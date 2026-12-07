---
title: "Expose local Clojure tools through MCP with optional packages"
doc_type: "adr"
lifecycle: "active"
status: "proposed"
agent_action: "reference_for_context"
updated: "2026-12-06"
---

# 029 Expose Local Clojure Tools Through MCP With Optional Packages

## Context

A Clojure developer or coding agent can use semidx to navigate source and a
project REPL to observe running code. The workflow currently requires separate
tooling for the second step. Users should be able to discover both capabilities
from the same MCP connection and use an existing project REPL or install the
components needed to run their own.
[Clojure REPL workflow](../agent-policy/tooling.md#clojure-repl-workflow) ·
[MCP capability discovery](../../SPEC.md#mcp-capability-discovery)

## Proposed Decision

Expose an opt-in Clojure development capability on the existing local stdio
MCP server. Keep the nREPL client in semidx. Keep runtime execution in a
separate local JVM, either an operator-approved existing project REPL or a
process semidx owns. Require the operator to authorize execution for the
configured root. A request to open a session reuses a verified candidate first
and may start a process only when explicitly requested. Results describe the
selected live session and the evidence for the loaded code. The source graph
continues to derive its answers through the frontend and source snapshot.
[nREPL protocol](https://spec.nrepl.org/) ·
[ADR 028](028_clojure_aliased_calls_within_a_closed_source_root.md)

Use optional data and executable distributions with a small versioned
manifest. The Clojure runtime package supplies a JVM, a bootstrap Clojure
runtime, pinned nREPL, and the means to prepare a project classpath. A separate
optional tools package supplies the linter and formatter. Detect approved
packages from operator-controlled locations. Keep package installation and
project dependency preparation explicit and outside server startup, indexing,
and queries. Package compatibility and missing prerequisites are discoverable
from MCP and CLI help.

This adds one Clojure adapter at the MCP edge and one package format for the
two distributions. Reusing the local nREPL protocol supports existing editor
sessions and keeps project dependencies in the JVM. Requiring a second MCP
server would add another setup and discovery path. Embedding a JVM in the
indexer would tie its distribution and lifetime to the Clojure runtime. Both
costs are avoidable with a local protocol client and opt-in archives.

## Consequences And Conformance

REPL operations can run project code and change a live process. The operator
must be able to inspect the selected scope and approve the root and an
existing endpoint. Sessions in one JVM share Vars and namespace state. The
managed path supplies a separate JVM when isolation is needed.
Version pins, platform builds, license notices, and maintenance of shipped
components belong to the optional distributions. [Plan 035](../plans/035_clojure_development_tools_and_optional_packages.md)
owns the release proofs and the fallback for absent packages.

| Constitution §11 question | Decision |
| --- | --- |
| Graph authority | Graph queries continue to answer from the published graph. REPL tools return scoped execution observations with separate evidence. |
| Entity nodes | This feature introduces no graph node kinds. Runtime sessions and package IDs are tool state. |
| Knowledge categories | Runtime results report observed, stale, or unverified inputs as applicable. They carry no graph resolution category. |
| Identity | Runtime session IDs are local to an MCP process and do not identify graph entities. Source identity uses the existing graph path. |
| Incrementality | Evaluation and package operations leave the publication lifecycle to the existing source scan and sync path. Check this with a mixed graph and REPL replay. |
| Language meaning | Namespace loading, Var lookup and macro expansion are Clojure runtime observations. Static language meaning remains in the Clojure frontend. |
| Consumer independence | MCP owns tool discovery and request handling. The graph core and frontend take no dependency on MCP, nREPL, JVM or package state. |
| Local operation | Graph operations remain local and usable without a JVM. Attach is local and operator-approved. Managed launch uses prepared local inputs. Network access for explicit package acquisition or dependency preparation is separate. |
