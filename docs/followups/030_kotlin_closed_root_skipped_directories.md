---
title: "Kotlin closed roots and directories the scan skips"
doc_type: "follow_up"
lifecycle: "completed"
status: "fixed"
agent_action: "historical_reference_only"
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

## Resolution

Fixed on 2026-12-06 under the
[ADR 023 skipped directories amendment](../adr/023_kotlin_cross_file_symbols_within_explicit_jvm_roots.md#skipped-directories-amendment-2026-12-06).
A directory the scan's exclusion policy skipped inside a Kotlin closed root,
hidden or not, now keeps that root open in the same pass that reads scan
diagnostics (`Index.applyScan`). `kotlin_scope.Scope.noteOmittedDirectories`
records, per root, the byte-least such directory, and the new
`omitted_directory` closure blocker leaves every lookup of that root
unresolved with the explanation "the scan did not ingest `<dir>` inside the
explicit Kotlin closed root, and the compilation may include what it holds".
Other roots keep resolving. When a directory comes, goes, or the named one
changes, the root's readers are reanalyzed. The Kotlin frontend now copies
resolver explanations into the batch, since this one is formatted rather than
static.

No supported evidence proves a skipped directory outside the compilation,
because the root directory the operator names covers its descendants. A root
stays closed by naming a directory without excluded directories in it. A root
of `.` with an excluded `.git` directory stays open, as described in ADR 023.

Compiler check, `kotlinc-jvm 2.4.21` with `kotlinc <root> -d <jar>` on the
reproduction above: an overload of `pick` under `build`, `.cache`, `.git`, or
the ingested hidden directory `.generated` inside the root reports overload
resolution ambiguity in `caller`; the same overload under `build` beside the
root compiles.

Required tests, all passing with `zig build test test-mcp`:

| Requirement | Test | Outcome |
| --- | --- | --- |
| Skipped directory created and removed in one long-lived index, fresh index at each step | `a directory the scan skips inside a Kotlin closed root keeps that root open and is named, as a fresh index does` (`tests/vertical_slice_test.zig`) | fact, then unresolved naming `a/src/build` for an empty and then a populated `build`, then fact after removal; Kotlin claims equal a fresh index in all 18 comparisons |
| The same through long-lived MCP | `a long-lived server keeps a Kotlin closed root open over a skipped directory inside it, as a fresh server does at each sync` (`src/mcp/root.zig`) | `semidx_sync` then `semidx_references`: fact → unresolved naming `comp_a/src/build` → fact, then the same for `comp_a/src/.cache`; projection, closure verdicts and both roots' rendered resolutions equal a fresh server at each sync |
| Hidden directory inside the root | both tests above | a skipped `.cache` opens the root and is named; a hidden directory the scan enters is ingested and its overload competes instead |
| Skipped directory outside every root | both tests above, and `Scope keeps a root open over each skipped directory inside it and names the byte-least one` | `build`, `outside/.cache`, `comp_b/build` and a root-prefix sibling change no call; the source state still changes |
| Other roots independent | all three | root `b` keeps its fact while `a` is open, and opens alone for `b/src/target` |
| Existing diagnostic and unit-budget cases | the vertical test, and `Kotlin closed-root closure responds to empty, broken, Java, scan-blocked, unavailable, and moved units` | a symbolic link and a spent unit budget still open their roots, and their explanation takes precedence over a named gap |

The [independent review](../reports/038_kotlin_closed_root_skipped_directories_review.md)
accepted the implementation at `538d16e`.
