---
title: "Cross-file call paths for all seven preview languages progress"
doc_type: "progress_log"
lifecycle: "active"
status: "in_progress"
agent_action: "reference_for_context"
updated: "2026-12-06"
---

# 034: Cross-File Call Paths For All Seven Preview Languages Progress

Progress log for
[Plan 034](../plans/034_cross_file_call_paths_for_all_preview_languages.md).

## Preconditions And Plan Readiness Gate, 2026-12-06

| Item | State |
| --- | --- |
| Measured revision | `cbafa4a` on `dev`, clean working tree |
| Toolchain | `./scripts/check-zig-version.sh`: Zig 0.17.1 matches the pin; tree-sitter CLI 0.26.3 |
| ADR 022 (Swift, Stage 1) | `accepted` by the operator in `cbafa4a` |
| ADR 028 (Clojure, Stage 2) | `accepted` by the operator in `0453e8e` |
| Overlapping work | Plans 015, 017, 025 and 033 are unfinished; none has uncommitted edits here. Plan 025 is delivered by this plan's Stage 1 |
| Java corpus | Apache Dubbo at `df9c5e13bc014ef492ec20824f8623a5e092a5b1`, clean, in a local cache outside the repository |
| Local oracles | `swift` 6.4.2 (`swiftlang-6.4.2.1.9`), `kotlinc`, OpenJDK 25.0.4.1, Clojure CLI (default runtime 1.12.4; Stage 2 pins 1.12.6 explicitly) |

No hard fail remains. Each stage names its inputs, the rule it relies on,
its stop condition and its verification commands. Stage 1 delegates to Plan
025, whose own start rule (ADR 022 accepted) holds; its gate is applied when
Stage 1 starts. Stage 2 applies the gate to ADR 028 and the oracle before
implementation, as the plan requires.

Execution decisions inside the plan's boundary:

- **Replay driver.** The stdio replay uses a disposable POSIX `sh` script
  outside the repository, with `jq` for reading responses. It is not a
  committed tool and nothing gates on it. Its procedure, enough to
  reimplement it: start one `semidx-mcp --root <root> [options]` process with
  stdin and stdout on two FIFOs; send `2026-07-28` `tools/call` requests one
  line at a time and read one response line after each: `semidx_sync {}`,
  then `semidx_find_definitions` with `{name, path, resolution: "fact"}` for
  each endpoint, each required to return exactly one definition; require
  both lookups to return the same `snapshot.token`; then `semidx_call_path`
  with `{from_entity_id, to_entity_id, snapshot_token}` and no `max_hops`;
  close stdin and require exit status 0.
- **Expectations before queries.** For each case the expected endpoints,
  declaration ranges, call-site line and hop count were fixed from the
  fixture or source before its request was sent. The Java expectation is the
  one Plan 032 recorded (endpoints, `found`, 3 hops, 73 candidates): Plan 032
  did not record the intermediate definitions, so each returned step was
  checked against the Dubbo source afterwards.
- **`MEMORY.md` length.** It is 390 lines at `cbafa4a`, above the 350-line
  bound that Plan 025's DoD checks. Its closure must compress it.

## Stage 0: Freeze And Replay The Existing Cases, 2026-12-06

Status: **completed**.

Binary: `zig build install -Doptimize=ReleaseSafe -p <scratch>` at `cbafa4a`,
`semidx-mcp 0.1.0-preview.4`, default candidate budget 100,000. Every server
exited with status 0, every sync reported `in_sync` with every unit `current`.

### Frozen Inputs

| Language | Root | Options | From | To |
| --- | --- | --- | --- | --- |
| Java | Dubbo `df9c5e1` | none | `dubbo-cluster/src/main/java/org/apache/dubbo/rpc/cluster/SingleRouterChain.java` `route`, lines 139-154 | `dubbo-cluster/src/main/java/org/apache/dubbo/rpc/cluster/router/RouterSnapshotSwitcher.java` `setSnapshot`, lines 58-63 |
| Kotlin | `fixtures/kotlin-cross-file` | `--kotlin-closed-root compilation_a --kotlin-closed-root compilation_b` | `compilation_a/src/sample/app/Callers.kt` `rule2ImportAlias`, line 51 | `compilation_a/src/sample/lib/Library.kt` `top`, line 65 |
| Python | disposable copy, below | none | `consumer.py` `run`, lines 2-3 | `pkg/sub.py` `ping`, lines 1-2 |
| Elixir | disposable copy, below | none | `lib/service.ex` `run`, lines 7-10 | `lib/helpers.ex` `format`, line 2 |
| Zig | `fixtures/vertical-slice/zig/imports` | none | `session.zig` `run`, lines 43-57 | `wire.zig` `writeString`, lines 4-6 |

The Python root copies the first tree of the test case at
`tests/vertical_slice_test.zig` lines 6150-6155, byte for byte:

| File | Content | SHA-256 |
| --- | --- | --- |
| `pkg/sub.py` | `def ping():\n    return 1\n` | `6b5603292b10f1454a3c0ce04b18a70d223a8a7f6e0ba30a62249c365b691440` |
| `pkg/__init__.pyi` | empty | `e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855` |
| `pkg/__init__.py` | empty | `e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855` |
| `consumer.py` | `from pkg import sub\ndef run():\n    sub.ping()\n` | `a6f5c8eedea3a4ae36fb8ab63f6c0bad5ae92909958931edef004334c8d6bb00` |

The Elixir root copies the four files of the test
`elixir Upkeep maintains cross-unit ExUnit test callers and open-import providers across edits`
(`tests/vertical_slice_test.zig` lines 8113-8152) before its first rescan,
each multiline literal written with its trailing newline:

| File | SHA-256 |
| --- | --- |
| `lib/helpers.ex` | `fe604a35511c9c357a3bb576217a3268a251f452d2b643f4835421353e3a97af` |
| `lib/service.ex` | `778e7871aef9f618db9896bb2b4b09cde3b1ac24ec92a38a066e3c6a2f2eb29c` |
| `lib/future_importer.ex` | `d9cd89047f57c5fc63ddbb755f4d183ac18d3956536f1331e7f41e3618557bc6` |
| `test/service_test.exs` | `af77e8d519c34eec1c071b67f37c5f905169166b38b4a0891ee51718188e98d8` |

The Zig fixture is used in place: `session.zig`
`5fcbde3bc7fdf0176549598ccb00876b18d5277754e7ac4ee468782b7e414932`, `wire.zig`
`a9c0bf4a8628f3fadb4dbb997e6ece96490720fe840e53762085b68247d4df13`. The Kotlin
fixture and its oracle label `r2-comp-a-import-alias` are used in place at
`cbafa4a`.

### Results

| Language | Units | Outcome | Hops | Candidates | Cross-file step (call site, producer) | Matches |
| --- | --- | --- | --- | --- | --- | --- |
| Java | 4050 | `found` | 3 | 73 | `SingleRouterChain.java:289` `logRouterSnapshot` to `RouterSnapshotSwitcher.setSnapshot`, `frontend.java` | yes |
| Kotlin | 12 | `found` | 1 | 1 | `compilation_a/src/sample/app/Callers.kt:51` to `Library.kt` `top`, `frontend.kotlin` | yes |
| Python | 4 | `found` | 1 | 1 | `consumer.py:3` to `pkg/sub.py` `ping`, `frontend.python` | yes |
| Elixir | 4 | `found` | 1 | 2 | `lib/service.ex:8` to `lib/helpers.ex` `format`, `frontend.elixir` | yes |
| Zig | 7 | `found` | 1 | 1 | `session.zig:44` to `wire.zig` `writeString`, `frontend.zig` | yes |

Every step is a `calls` assertion with resolution `fact` and freshness
`current`. Returned declaration ranges equal the frozen ones.

The Java path is `route` (139-154) to `routeAndPrint` (156-160, call at 150)
to `logRouterSnapshot` (279-307, call at 158) to `setSnapshot` (call at 289).
The source at line 289 is `routerSnapshotSwitcher.setSnapshot(message);` on
a field declared `RouterSnapshotSwitcher` (line 78) and imported by its
single-type import (line 31), which is the admitted Java receiver rule.

Kotlin control: the same request with both `--kotlin-closed-root` options
omitted ends `no_path` after one candidate, citing the call `work` as
`unresolved` ("Kotlin call in a top-level function has no established member
receiver"). The cross-file step depends on the option, as the row's scope
states.

### Known Coverage Boundary Per Language

| Language | Scope of the qualified family | Known unsupported family |
| --- | --- | --- |
| Java | Derived Java source-root visibility (ADR 004, ADR 008) | On-demand and static imports, classpath symbols, and calls through a supertype with no indexed source ([Follow-up 011](../followups/011_java_cross_module_visibility.md), [Follow-up 020](../followups/020_java_external_supertype_leaves_the_chain_open.md)) |
| Kotlin | Opt-in closed roots (ADR 023 rule 2) | Calls with arguments, after a parameter read or in lambdas, and extensions ([Follow-up 024](../followups/024_kotlin_package_and_receiver_coverage.md)) |
| Python | Indexed package and module (ADR 024) | Method calls through dynamic dispatch and untyped value receivers (ADR 025) |
| Elixir | Closed open import in one application scope (ADR 019, ADR 020) | Framework and custom `use`, `import Kernel, only:` ([Follow-up 025](../followups/025_elixir_remaining_macro_and_protocol_surface.md)) |
| Zig | Literal relative local `@import` (ADR 006) | Package imports, receiver dispatch and container-member targets ([Follow-up 006](../followups/006_zig_cross_unit_and_member_calls.md)) |

No regression was found, so no owning plan or follow-up needed a repair.

## Stage 1: Deliver Plan 025

Status: **completed**, 2026-12-06. Plan 025 is closed and owns the stage
evidence in its [progress log](025_swift_member_calls_within_swiftpm_targets_progress.md),
including its closure review, which narrowed ADR 022 for hidden files,
`resources:`, and nested manifests.

| Plan 025 stage | State |
| --- | --- |
| 1. Module surface recording | completed, 2026-12-06 |
| 2. Target-scope projection and cross-file facts | completed, 2026-12-06 |
| 3. Invalidation | completed, 2026-12-06 |
| 4. End-to-end proof and closure | completed, 2026-12-06 |

Selected Swift case for the Stage 3 replay, frozen from the fixture at the
Plan 025 closure commit:

| Item | Value |
| --- | --- |
| Root | `fixtures/swift-target-scope`, no options |
| From | `Sources/Core/Box.swift` `run`, lines 5-7 |
| To | `Sources/Core/sub/More.swift` `pick`, lines 2-4 |
| Call site | `Sources/Core/Box.swift` line 6 |
| Edit history | remove `Sources/Core/sub/More.swift` (withdrawal: `run`'s `pick` call becomes unresolved), then restore its bytes (recovery) |
| Scope | One conventional SwiftPM target under ADR 022 |
| Known unsupported family | `enum` and `actor` members, top-level and receiver calls, cross-target calls ([Follow-up 026](../followups/026_swift_module_and_extension_resolution.md)) |

## Next

Stage 2: the Clojure alias slice of ADR 028, starting with its readiness gate
and the pinned Clojure 1.12.6 oracle.
