---
title: "Independent review of Kotlin closed-root scan completeness"
doc_type: "review"
lifecycle: "completed"
status: "final"
agent_action: "historical_reference_only"
updated: "2026-12-06"
---

# 038 Independent Review Of Kotlin Closed-Root Scan Completeness

Reviewed `538d16e`, which resolves
[Follow-up 030](../followups/030_kotlin_closed_root_skipped_directories.md)
under [ADR 023](../adr/023_kotlin_cross_file_symbols_within_explicit_jvm_roots.md#skipped-directories-amendment-2026-12-06).

## Findings

- **P3, documentation, fixed.** The amendment and MCP reference described
  every Git working copy at `.` as open. In a live MCP test, `.` with a
  regular `.git` marker file still resolved top-level calls, receiver calls
  and signature types. Replacing the file with a directory made all three
  unresolved and named `.git`. The documentation now ties the rule to a
  skipped directory. Git uses a marker file in linked working trees.
  [Git repository layout](https://git-scm.com/docs/gitrepository-layout)
- **Existing discovery gap, deferred from this fix.** In the live probe,
  full `semidx_health` returned identical per-language status before and after
  a Kotlin root became incomplete. The query explanation contained the missing
  directory. Report configured roots, effective closure, and a structured
  blocker with a repository-relative path where known in full health. Tie the
  values to the published snapshot and expose disabled, closed and open modes.
  Cover Kotlin and Clojure through the same interface. Add controls for opt-in
  off, configured and closed, and configured with a missing or incomplete root.
  [MCP capability discovery](../../SPEC.md#mcp-capability-discovery)

## Independent Verification

- `kotlinc-jvm 2.4.21` compiled the source root as supplied, including when the
  competing declaration was in a sibling directory. Moving it into the skipped
  `build` or `.git` directory inside the compilation caused overload ambiguity.
- In both Debug and ReleaseSafe, a long-lived MCP and a fresh MCP agreed across the
  initial facts, the sibling directory, an added `build` directory, an earlier
  `.cache` gap, removal of each gap, and a skipped `.git` directory. The bare
  `pick()` call, the typed receiver's `ping()` call, and the `Token` signature
  type had the expected exact text. The second configured root retained its
  facts. The explanations survived the batch and scratch allocator lifetimes.
- `./scripts/check-zig-version.sh` matched Zig 0.17.1. `zig fmt --check build.zig
  src tests` passed. `zig build test-core test test-mcp -Dtree-sitter-prefix=
  /opt/homebrew/opt/tree-sitter -j5 --summary all` with a fresh local cache
  passed 28 of 28 steps, with 531 passing tests and two expected skips.

| Criterion | Score | Evidence |
| --- | --- | --- |
| Semantic correctness | 2 | Kotlin compilation includes both skipped directories. MCP withholds their potentially incorrect program relationships. |
| Supported coverage | 2 | All three closed-root fact families survive a complete scan and an omitted path outside the root. |
| Incremental equivalence | 2 | Each staged edit matches a fresh process, including the change in the named gap and removal of the last one. |
| Failure handling | 2 | Open roots surface a readable explanation. The committed scope and vertical-slice tests cover existing scan diagnostic and unit-budget precedence. |

**Decision: implementation accepted.** Keep fail-closed behavior for skipped
subdirectories. For regular use, document an explicit source directory only
when it contains the full input set of one compilation covered by ADR 023.
An independently verified source set could extend this later.

Include `538d16e` in the installable preview. The current `0.1.0-preview.5`
candidate was built from `0a1af6b` and lacks the correction. Rebuild once from
the accepted release revision, regenerate all digests and package references,
and qualify those bytes on the public macOS 15.0 arm64 build in
[Plan 037 Stage 2](../plans/037_first_installable_mcp_preview.md#stage-2--qualify-the-installed-preview).
