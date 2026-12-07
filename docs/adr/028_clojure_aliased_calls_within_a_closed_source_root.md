---
title: "Resolve Clojure calls through explicit aliases within a closed source root"
doc_type: "adr"
lifecycle: "active"
status: "accepted"
agent_action: "reference_for_context"
updated: "2026-12-06"
---

# 028: Resolve Clojure Calls Through Explicit Aliases Within A Closed Source Root

## Context

The [Clojure preview](../spec/capability_matrix.md#clojure) resolves calls
within one unit. [Plan 034](../plans/034_cross_file_call_paths_for_all_preview_languages.md)
needs one exact cross-file family. A written alias and a known classpath
resource give a small starting point. The Clojure documentation describes
alias resolution and the order among `.clj`, `.cljc`, and compiled resources.
Namespaces can change during execution. This decision concerns the static
declaration selected by the compiler under stated source inputs.
[Using Libs](https://clojure.org/reference/libs) ·
[Namespaces and aliases](https://clojure.org/guides/learn/namespaces#_require)

## Decision

Add one optional `--clojure-closed-root <dir>` to the local MCP server.
The directory is relative to `--root`, with `.` allowed. The operator asserts
that it is the only project source entry on the Clojure/JVM classpath for
the admitted namespaces. The compilation uses the standard Clojure runtime
and JDK. The assertion excludes alternate `.cljc` or AOT resources, library
or generated declarations of the same namespaces, custom loading, and
compile-time changes to namespace aliases or Var declarations. The indexer
validates the configured path using the existing closed-root safety rules
and reads local source. The caller supplies the classpath assertion.
Reconfiguring the option takes a new process. The discovery identity still
describes the inputs to the scan. Record analysis options beside that identity
when comparing graphs. Clojure and Kotlin scopes are independent because they
apply to disjoint sets of source units.
[ADR 014](014_distinguish_snapshot_analysis_from_working_copy_sync.md)

The first slice admits a direct `(p/f ...)` form in the body of an ordinary
top-level, single-arity `defn` with a vector of simple parameters. The caller's
first and only `ns` form supplies `(:require [app.provider :as p])`, using
literal namespace and alias symbols. Admit only one binding of `p` and this
libspec shape. Match `app.provider` to the canonical classpath-relative `.clj`
resource inside the same root and require that the file declares that
namespace. The provider must expose exactly one ordinary public `defn` of
that name with one fixed arity matching the call. Inspect the declaration
surface for redefinitions and namespace changes. For this first slice,
admit a file surface of one plain `ns` followed by ordinary `defn` or
`defn-` forms, with the literal require clauses above. Treat metadata,
redefinitions of `ns`, `defn` or `defn-`, and other unsupported top-level
forms as reasons to withhold the new facts for that unit. Keep nested call
analysis under the existing lexical rules.

The lookup uses the namespace and written alias. Missing, ambiguous,
private, stale, out-of-root and unsupported targets stay unresolved with
the qualifier preserved. A partial scan that cannot establish resource
visibility withholds the new facts until a complete scan succeeds.

**Amendment, 2026-12-06 (Plan 034 closure review).** A scan is partial for
the root when it reached its unit budget, or when, inside the root or above
it, it reported a diagnostic or skipped a directory by the exclusion policy
(such as `target` or `build`), wherever a `require` can reach. `require`
derives a resource path from the namespace by writing every `.` as `/` and
every `-` as `_`. No resource path therefore has a segment that starts with
`.` or contains `-`, so `.git`, `.cache`, or `zig-out` below the root hides
nothing a `require` loads; loading any other path is custom loading, which the
assertion excludes. Probe G on Clojure 1.12.6 confirmed both: `(require
'.git.x)` looks for `/git/x.clj`, `(require 'demo..cache.x)` for
`demo//cache/x.clj`, and `(require 'zig-out.y)` for `zig_out/y.clj`, and each
failed to find the file present at `.git/x.clj`, `demo/.cache/x.clj`, or
`zig-out/y.clj`. The skipped directories are part of the source-state identity
([ADR 014](014_distinguish_snapshot_analysis_from_working_copy_sync.md) D2), so
one appearing or leaving rechecks every resource reader. The file surface is
read to a bounded depth; a form nested deeper is treated as metadata, so the
surface is withheld instead of read in part.
With the option omitted, the existing Clojure preview is the baseline.

The fact is a `CALLS` relationship to the current source declaration behind
the selected Var. Use Clojure provenance on that assertion. Register the
lookup by canonical resource path before checking availability, and record
the provider dependency on success. A provider addition, removal, move,
parse failure, or relevant surface change rechecks affected readers.

## Consequences And Conformance

The slice supports a small declared classpath and direct calls. Broader
lexical scope and macro handling remain in
[Follow-up 008](../followups/008_clojure_lexical_scope_coverage.md).
[Plan 034](../plans/034_cross_file_call_paths_for_all_preview_languages.md)
owns the pinned oracle, neighboring counterexamples and fresh-index replay.
An exploratory offline run on Clojure 1.12.6 resolved `p/value` to
`demo/provider.clj:2`, despite a same-name function in a second namespace.
With that provider changed to `defn-`, a fresh compilation rejected the
call as private. The runtime test oracle belongs to development verification.

| Constitution §11 question | Decision |
| --- | --- |
| Graph authority | The frontend emits a graph fact from the parsed alias and current provider declaration. |
| Entity nodes | The target is the existing callable entity in its source unit. |
| Knowledge categories | Absent proof produces an attributed unresolved claim. |
| Identity | Existing declaration identity and correspondence rules apply across edits. The alias affects the relationship target. |
| Incrementality | Resource readers and provider dependencies trigger reanalysis. Queries see the published snapshot. |
| Language meaning | Clojure alias and Var selection stay in the frontend. `CALLS` retains its existing core meaning. |
| Consumer independence | The MCP option supplies analysis context. The call fact remains a graph fact usable by other consumers. |
| Local operation | The indexer uses local source and parser inputs. Expected results can be checked with a separate local Clojure process. |
