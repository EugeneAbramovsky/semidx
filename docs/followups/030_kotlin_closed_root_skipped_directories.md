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

Confirmed with `kotlinc-jvm 2.4.21` in the independent recheck of Plan 034.

## Source

The fix cycle for the [Plan 034 closure review](../reports/034_cross_file_call_paths_for_all_preview_languages_progress.md)
found that a SwiftPM target compiles files under a directory the scan skips by
name, such as `build`, while the index treated the target as complete. Swift
and Clojure now treat such a directory as a gap. The same question applies to
a Kotlin closed root of
[ADR 023](../adr/023_kotlin_cross_file_symbols_within_explicit_jvm_roots.md),
and it was answered in the
[independent recheck](../reports/034_cross_file_call_paths_for_all_preview_languages_progress.md#independent-recheck-of-fix-cycle-1-2026-12-06).

## Current Behavior

A Kotlin closed root is marked incomplete by a scan diagnostic inside it, or
by a spent unit budget (`kotlin_scope.noteScanDiagnostic`). A directory the
exclusion policy skips inside the root, such as `build`, `target`, or `deps`,
reports no diagnostic, so the root stays closed. The scan now records those
directories (`SourceScan.omitted_directories`), and the source-state identity
hashes them (ADR 014 D2, `semidx-source-state-v2`), but the Kotlin scope does
not read them.

## Reproduction

Place `fun caller(): Int = pick()` in `Caller.kt` and `fun pick(): Int = 41`
in `Provider.kt`, both in package `demo`. The directory compiles normally.
Start MCP with `--kotlin-closed-root .` and add `build/Overload.kt` with
`fun pick(): Int = 107` in the same package. `kotlinc <root> -d <output.jar>`
reports overload ambiguity in `caller`. After `semidx_sync`, MCP still
publishes a current `CALLS` fact to `Provider.kt`. The same false fact occurs
on the parent revision `9037b14`. Repeating the compiler check with the
overload under `.cache` or `.git` also produces ambiguity. A leading dot
alone therefore does not prove that a directory is outside the compilation.

## Why Deferred

Plan 034 replays the existing Kotlin rule and owns the Swift and Clojure
changes. The Kotlin repair needs its own closure rule under ADR 023. That
ADR's operator assertion names the root's Kotlin files as the inputs. Any
exception for a skipped directory needs explicit evidence that the selected
compilation excludes it.

## Acceptance Direction

- Keep a Kotlin root open over skipped directories that can contain compilation
  inputs, in the same path that handles scan diagnostics. Amend ADR 023 to
  specify any supported way to prove that a skipped directory is outside the
  compilation.

## Required Tests

- A skipped directory inside a Kotlin closed root, created and removed in one
  long-lived index, compared with a fresh index at each step.
- Controls: a skipped directory outside every root, a hidden directory inside
  the root, and the existing diagnostic and unit-budget cases.
