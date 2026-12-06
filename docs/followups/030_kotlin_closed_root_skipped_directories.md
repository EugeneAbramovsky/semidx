---
title: "Kotlin closed roots and directories the scan skips"
doc_type: "follow_up"
lifecycle: "active"
status: "open"
agent_action: "use_as_input_for_future_plan_only"
updated: "2026-12-06"
---

# Kotlin Closed Roots And Directories The Scan Skips

## Classification

`bug`

Suspected; not yet reproduced with a Kotlin compiler.

## Source

The fix cycle for the [Plan 034 closure review](../reports/034_cross_file_call_paths_for_all_preview_languages_progress.md)
found that a SwiftPM target compiles files under a directory the scan skips by
name, such as `build`, while the index treated the target as complete. Swift
and Clojure now treat such a directory as a gap. The same question applies to
a Kotlin closed root of
[ADR 023](../adr/023_kotlin_cross_file_symbols_within_explicit_jvm_roots.md),
and it was not answered in that cycle.

## Current Behavior

A Kotlin closed root is marked incomplete by a scan diagnostic inside it, or
by a spent unit budget (`kotlin_scope.noteScanDiagnostic`). A directory the
exclusion policy skips inside the root, such as `build`, `target`, or `deps`,
reports no diagnostic, so the root stays closed. The scan now records those
directories (`SourceScan.omitted_directories`), and the source-state identity
hashes them (ADR 014 D2, `semidx-source-state-v2`), but the Kotlin scope does
not read them.

## Expected Benefit

If `kotlinc` compiles a `.kt` file below such a directory into the root's
compilation, a declaration there can compete with the one a Kotlin fact names,
and the fact would be false. A Swift oracle showed the same shape (ADR 022
Probe E).

## Why Deferred

The Plan 034 review blockers concerned Swift and Clojure. Changing Kotlin's
closure needs its own compiler oracle: whether the asserted single compilation
includes files below such a directory, and whether hidden ones count. The
ADR 023 operator assertion names the root's Kotlin files as the inputs, and
says nothing about directories semidx does not read.

## Acceptance Direction

- Reproduce with `kotlinc` on a root whose `build/Overload.kt` declares a
  competing top-level function or member, against a fact the index records.
- If reproduced, block the root on a skipped directory inside it, in the same
  place that reads scan diagnostics, and amend ADR 023.

## Required Tests

- A skipped directory inside a Kotlin closed root, created and removed in one
  long-lived index, compared with a fresh index at each step.
- Controls: a skipped directory outside every root, and the existing
  diagnostic and unit-budget cases.
