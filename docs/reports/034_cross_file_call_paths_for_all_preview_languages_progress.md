---
title: "Cross-file call paths for all seven preview languages progress"
doc_type: "progress_log"
lifecycle: "completed"
status: "completed"
agent_action: "historical_reference_only"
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


## Stage 2: Deliver The Clojure Alias Slice, 2026-12-06

Status: **completed**.

### Oracle and readiness gate

[`fixtures/clojure-cross-file/`](../../fixtures/clojure-cross-file/README.md)
holds the three-file oracle in one source root. On Clojure 1.12.6 and OpenJDK
25.0.4.1, offline, each run in a fresh JVM on a copy:

| Run | Result |
| --- | --- |
| As committed: `ns-resolve` of `p/value` in `demo.caller`, then `(demo.caller/run 1)` | `#'demo.provider/value`, `demo/provider.clj` line 2, not private, `([x])`; `provider:1`. Loading `demo.other` afterwards leaves the resolution unchanged |
| Provider changed to `defn-` | `Syntax error (IllegalStateException) compiling p/value at (demo/caller.clj:4:3). var: #'demo.provider/value is not public` |
| Caller requires `[demo.other :as p]` | `demo/other.clj` line 2; `other:1` |

Compiler and parser stay separate: the oracle is the Clojure runtime above;
the indexer parses with the tree-sitter-clojure pin. The oracle agrees with
ADR 028's exploratory run, so the readiness gate has no hard fail.

### What changed

- `src/mcp/main.zig`, `src/mcp/root.zig`, `src/mcp/sync.zig`, `src/root.zig`:
  `--clojure-closed-root <dir>`, given at most once, normalized and checked by
  the Kotlin closed-root path rules and `checkRelativeDirectory`, carried into
  the index and across a recovery rebuild.
- `src/frontends/clojure.zig`, producer version `plan-034+ts-abi{N}`: the
  admitted-surface check, the `clojure.surface` and `clojure.arity` labels, the
  alias rule, and provider dependencies. With the option omitted, the
  Clojure context is empty and the existing preview is the baseline.
- `src/frontends/clojure_resources.zig` (new): the root, resource-path lookup,
  scan completeness, and resource-path hints and aspects.
- `src/frontends/reader_hints.zig` (new): the aspect and hint table that Swift
  and Clojure share; `Upkeep` now compares both languages' aspects under one
  set of changed keys. Swift's behavior is unchanged.

### Decisions inside ADR 028's boundary

| # | Decision | Why |
| --- | --- | --- |
| C1 | An "ordinary single-arity `defn`" is `(defn name [params] ...)` or with a docstring before the vector; an attribute map or several arities is not. A caller must be `defn` with plain-symbol parameters and no `&`. | An attribute map can make a definition private; ADR 028 admits simple parameters only. |
| C2 | An alias call is decided only where the existing lexical rule knows no enclosing form binds or rewrites. | ADR 028 keeps nested call analysis under the existing lexical rules. |
| C3 | Metadata anywhere in a unit makes its surface unadmitted. | ADR 028 lists metadata as a reason to withhold. |
| C4 | A namespace maps to its resource by `.` to `/` and `-` to `_`; a namespace needing other munging is not looked up. | Clojure's munging of other characters is not reproduced. |
| C5 | An indexed `.cljc` unit with the resource's name makes the call unresolved. | The operator asserts there is none; when there is, the indexer does not decide which one loads. |
| C6 | A scan diagnostic about a path inside the root, or a directory containing it, withholds every alias fact until a complete scan; the change reaches every reader. | ADR 028's partial-scan rule. |
| C7 | A reader depends on a provider that is not current, as on one a fact names. | So the provider's analysis later in the same batch reaches it. |
| C8 | A Clojure move inside the root is a relocation even within one directory. | It changes the resource path the unit occupies. |
| C9 | Another unit of the root that declares the same namespace makes the call unresolved, and such a unit is also filed under the canonical resource key of the namespace it declares. | Closure review finding R1 below. |

### Tests

| Risk | Test |
| --- | --- |
| A Clojure alias names one current public declaration | `Clojure alias calls resolve through a closed source root under ADR 028`: the oracle positive, the retarget to the decoy, a root below the scan root; unresolved with the qualifier kept for the private twin, a qualifier that is no alias, a missing provider, a provider that does not parse, another namespace, an unsupported form, metadata, an attribute map, a redefinition of `defn`, a duplicate name, a variadic target, a wrong arity, a `.cljc` twin, an alias bound twice, a caller with another form or a `:refer` clause, a destructuring caller, a call under `let`, and a caller outside the root. The existing same-unit lexical tests are unchanged and pass. |
| Readers track successful and missing lookups | `Clojure alias calls after provider and alias edits equal a fresh index, and reach only their readers (ADR 028)`: provider absent, added, removed, restored; alias retargeted and back; provider made private and public; provider moved off its path and back; a `.cljc` twin added and removed; provider parse broken and restored. Every step equals a fresh index by caller path, name, call site, and target or reason. Adding the provider and editing it each reanalyze the provider and its one reader (2 analyses); an edit to `demo/other.clj`, which no reader looked up, reanalyzes that unit alone (1 analysis). |
| The option scopes the new resolution | `Server validates clojure_closed_root, preserves source_state_id, scopes the alias rule, and keeps it across rebuild`: the same `source_state_id` with and without the option, the fact only with it, refusals for an absolute path, a `..` segment, an excluded, missing, or file path, and a symbolic link, and the root kept across a recovery rebuild. Binary smoke: `missing_dir`, `../x`, and `/abs` exit 1 naming the reason; the option given twice exits 2. |

Before and after: with the Clojure aspects left out of `Upkeep`'s after-state,
the edit-history test fails at "provider added", because the reader that
looked up a missing resource is never woken. With them, every step passes.

### Verification

| Command | Result |
| --- | --- |
| `zig fmt --check build.zig src tests` | pass |
| `zig build test --summary all` | 26/26 steps succeeded |
| `zig build test-mcp --summary all` | 15/15 steps, 113/114 tests passed, 1 skipped (the existing skip) |
| stdio replay, `--root fixtures/clojure-cross-file --clojure-closed-root .` | `demo/caller.clj` `run` (3-4) to `demo/provider.clj` `value` (2): `found`, 1 hop, call site line 4, `fact`, `current`, `frontend.clojure` |
| the same with the option omitted | `no_path`, citing `value` qualified by `p`, unresolved: "the symbol names nothing defined in the analyzed source unit" |

### Drift control

Updated: the [capability matrix](../spec/capability_matrix.md#clojure)
Clojure section, the `SPEC.md` slice row, the
[local preview reference](../mcp/local_preview.md) launch table and
source-state identity note, `MEMORY.md`, `GLOSSARY.md` ("closed source root"),
and [Follow-up 008](../followups/008_clojure_lexical_scope_coverage.md) with its
index row. ADR 028 needs no change: the implementation stays inside its rule.

## Closure Review Of The Clojure Slice, 2026-12-06

Reviewed scope: `42016be` against ADR 028 and the oracle. Self-review by the
executing agent; the plan's independent closure review is still to come.

| # | Finding | Evidence | Disposition |
| --- | --- | --- | --- |
| R1 | Confirmed, P1: a second unit in the root declaring `(ns demo.provider)` at another path, loaded after the caller, redefines `demo.provider/value`; semidx still named `demo/provider.clj`. ADR 028 asks the rule to inspect the surface for namespace changes. | On Clojure 1.12.6, in an nREPL on the oracle classpath: after `(load "demo/impostor")`, `ns-resolve` of `p/value` gives `demo/impostor.clj` line 2 and `(run 1)` returns `impostor:1`. A plain `require` of such a file fails with `namespace 'demo.impostor' not found`, so only loading the operator excludes reaches it. | **Fixed** (decision C9): the lookup scans the root's units for another declaration of the namespace, and that unit's aspects are filed under the namespace's canonical resource key too. Tests: the table case "a namespace redeclared at another path" and the edit-history steps "a redeclaring unit added" and "removed". Before and after: without the canonical-key aspect, the edit history fails at "a redeclaring unit added"; with it, every test passes (394/395, the existing skip). |

Accepted at this revision after 1 fix cycle, subject to the independent
review.

## Stage 3: Qualify All Seven, 2026-12-06

Status: **evidence complete; closure awaits the independent review**.

One ReleaseSafe binary built from the clean tree at `ddf51f5`
(`semidx-mcp 0.1.0-preview.4`, SHA-256
`699a47f38cb92765d07f02fc6812c121ba85e92241efd285250166095ead2c68`), Zig
0.17.1, tree-sitter runtime 0.26.3, default candidate budget 100,000. Grammar
pins: Java `e10607b`, Clojure `e43eff8`, Zig `6479aa1`, Python `293fdc0`,
Elixir `e2d9e6e`, Kotlin `77dd60e`, Swift `82bb3a5`. Oracles: `kotlinc-jvm`
2.4.21 (Plan 026 labels), Apple Swift 6.4.2 (Plan 025 fixture), Clojure 1.12.6
on OpenJDK 25.0.4.1 (Stage 2). Every request used the stdio procedure of the
readiness section; every server exited 0.

| Language | Corpus or fixture | Scope | Endpoints | Outcome | Known unsupported family |
| --- | --- | --- | --- | --- | --- |
| Java | Dubbo `df9c5e1` | derived source root, default options | `SingleRouterChain.java` `route` → `router/RouterSnapshotSwitcher.java` `setSnapshot` | `found`, 3 hops, 73 candidates; cross-file step at `SingleRouterChain.java:289` | on-demand and static imports, classpath and external supertypes |
| Kotlin | `fixtures/kotlin-cross-file` | `--kotlin-closed-root compilation_a --kotlin-closed-root compilation_b` | `compilation_a/.../Callers.kt` `rule2ImportAlias` → `.../Library.kt` `top` | `found`, 1 hop, call site 51 | calls with arguments, after parameter reads, in lambdas, extensions |
| Python | disposable copy of the `vertical_slice_test.zig` 6150-6155 tree | indexed package and module | `consumer.py` `run` → `pkg/sub.py` `ping` | `found`, 1 hop, call site 3 | method calls through dynamic dispatch, untyped receivers |
| Elixir | disposable copy of the `vertical_slice_test.zig` 8113-8152 tree | closed open import in one application | `lib/service.ex` `run` → `lib/helpers.ex` `format` | `found`, 1 hop, call site 8 | framework and custom `use`, `import Kernel, only:` |
| Zig | `fixtures/vertical-slice/zig/imports` | literal relative `@import` | `session.zig` `run` → `wire.zig` `writeString` | `found`, 1 hop, call site 44 | package imports, receivers, container-member targets |
| Swift | copy of `fixtures/swift-target-scope` | one conventional SwiftPM target (ADR 022) | `Sources/Core/Box.swift` `run` → `Sources/Core/sub/More.swift` `pick` | `found`, 1 hop, call site 6 | `enum` and `actor`, top-level, receiver, protocol, and cross-target calls |
| Clojure | copy of `fixtures/clojure-cross-file` | `--clojure-closed-root .` (ADR 028) | `demo/caller.clj` `run` → `demo/provider.clj` `value` | `found`, 1 hop, call site 4 | aliases under binding forms or macros, `:refer`, multi-arity, metadata, other munging |

Every step is a current `calls` fact from the language's own producer, and the
Java, Kotlin, Python, Elixir, and Zig rows equal their Stage 0 results exactly.

Withdrawal and recovery, each in one server process on a copy: the provider
file was moved out of the root and back, with `semidx_sync` after each move.

| Language | Before | Withdrawn | Recovered | Fresh process after recovery |
| --- | --- | --- | --- | --- |
| Swift | `found` (revision 18, 12 units) | `pick` has no definition; `run`'s call unresolved: "neither `Box` nor an extension that may extend it declares a member named `pick`" (11 units) | `found`, same definitions and call site (12 units) | `found`, same definitions and call site |
| Clojure | `found` (revision 5, 3 units) | `value` has no definition; `run`'s call unresolved with qualifier `p`: "no `demo/provider.clj` resource for namespace `demo.provider` exists in the Clojure closed root" (2 units) | `found`, same definitions and call site | `found`, same definitions and call site |

The copies equal the committed fixtures after the replay.

### Closure verification

| Command | Result |
| --- | --- |
| `./scripts/check-zig-version.sh` | Zig 0.17.1 matches |
| `zig fmt --check build.zig src tests` | pass |
| `zig build test-core -Dgrammars-dir=/nonexistent -Dtree-sitter-prefix=/nonexistent --summary all` | 6/6 steps succeeded |
| `zig build test --summary all` | 26/26 steps, 394/395 tests passed, 1 skipped (the existing skip) |
| `zig build test-mcp --summary all` | 15/15 steps succeeded |
| `zig build preview-gate` | exit 0, 48 hard passes, no hard failure |
| `./scripts/check-plan-status.sh --check`, `./scripts/check-register-status.sh --check`, `./scripts/check-readme-stewardship.sh --all` | no drift |
| `wc -l MEMORY.md RULES.md` | 349 and 174 |

### Definition of done

| Condition | State |
| --- | --- |
| All seven rows include a confirmed cross-file step | met, table above |
| The two new families have negative and edit evidence | met: Plan 025 and Stage 2 tests, and the withdrawal and recovery table |
| The independent review accepts closure | **open**: the independent review below blocked closure on three findings; fix cycle 1 awaits its recheck |
| Plan and log `completed` | open until the review |

The plan and this log stay `in_progress` until an independent reviewer
accepts closure.

## Independent Closure Review, 2026-12-06

Reviewed the final runtime at `ddf51f5`, the Stage 3 evidence at `ee2cecb`,
and the current tree at `bdb448b`. Runtime source, build files, and tests
agree across those revisions. The review reproductions used local
ReleaseSafe `semidx-mcp`, Zig 0.17.1, Swift 6.4.2, and Clojure 1.12.6.

### Open Findings

1. **P1 — Swift treats targets with omitted sources as closed.** The
   [scanner](../../src/source/discovery.zig#L250) silently skips any directory
   with a name in the global exclusion list, including
   [`build`](../../src/source/scan.zig#L85). Swift target closure uses only
   [known graph units](../../src/frontends/swift_modules.zig#L254).
   In a conventional SwiftPM executable target `Core`, `Box.run()` calls
   `pick(7)`. `Sources/Core/More.swift` defines `Box.pick()` returning 41.
   `Sources/Core/build/Overload.swift` defines `Box.pick(_ value: Int)`
   returning `value + 100`. `swift run Core` compiles and prints 107.
   MCP emits a current fact naming the zero-argument declaration in
   `More.swift`. Moving `Overload.swift` out of `build` and back gives
   fact → unresolved → fact in both the long-lived and fresh indexes.
   Carry source discovery completeness into Swift target closure. A
   potentially compiled path omitted by scan policy must open the target,
   and a change of that completeness must reach its readers.
2. **P1 — Swift ignores manifest side effects inside `.package(...)`.**
   [`conventionalManifest`](../../src/frontends/swift.zig#L864) skips the
   whole dependency call subtree at line 873. In an otherwise conventional
   manifest, create `let core = Target.executableTarget(name: "Core")`,
   use `targets: [core]`, and pass `.package(path: { core.exclude =
   ["More.swift"]; return "Dependency" }())` with a local dependency.
   The manifest excludes `More.swift`, which defines `Box.pick()` returning
   41. A visible global `pick()` returns 99. `swift run Core` prints 99,
   while MCP emits a current fact to `More.swift`. Keep the plain literal
   dependency path supported and classify dependency arguments that can
   execute code as custom. Inspect layout hazards inside the argument
   expressions.
3. **P2 — Clojure metadata scanning exhausts the stack at startup.**
   [`readSurface`](../../src/frontends/clojure.zig#L217) calls the recursive
   [`hasMeta`](../../src/frontends/clojure.zig#L173) without a depth limit.
   It runs in [default analysis](../../src/frontends/clojure.zig#L298) too.
   A 256,033-byte source with a plain namespace and one ordinary function
   whose body is a vector nested 128,000 times exits by SIGABRT after a
   segmentation fault in `hasMeta`. Both startup modes reproduce it.
   The pre-Plan-034 ReleaseSafe binary exits 0 on the same file. Bound
   the traversal and withhold the surface when its depth budget is reached.
   Exercise the default and closed-root startup paths in the regression check.

### Verified Evidence

- SwiftPM `swift package describe --type json` omits hidden files, hidden
  directories, and `.copy` or `.process` resource contents from target
  sources. It lists both a nested `Package.swift` and its neighboring Swift
  file in the enclosing target. The MCP twin cases reproduce all five
  unresolved outcomes and the visible-extension positive. This confirms
  the specific H, S, and P amendments.
- All seven frozen call paths replayed on the same binary with current fact
  steps at the recorded sites. The Kotlin and Clojure default controls
  returned `no_path`. The Swift fixture agreed with a fresh server before
  provider removal, after removal, and after recovery.
- Clojure's duplicate namespace, private provider, and alias retarget
  edits agreed with fresh indexing. A local JVM also confirmed that
  loading `demo/impostor.clj` changes the selected Var source from
  `demo/provider.clj` to `demo/impostor.clj`.
- `zig fmt --check build.zig src tests` passed. `zig build test-core test
  test-mcp preview-gate --cache-dir <empty> -Dtree-sitter-prefix=/opt/homebrew/opt/tree-sitter
  -j5 --summary all` exited 0 with 42 of 42 steps and 528 of 530 tests,
  with two expected skips. The parser-free `test-core` lane, plan and
  register checks also passed.

| Criterion | Score | Evidence |
| --- | --- | --- |
| Semantic correctness | 0 | Two SwiftPM builds select a different declaration from the current graph fact. |
| Supported coverage | 2 | All seven exact cross-file paths replayed, along with the opt-in and Swift source membership controls. |
| Incremental equivalence | 2 | The tested Swift and Clojure edits matched fresh indexing, including the Swift exclusion case's incorrect fact. |
| Failure handling | 0 | Clojure surface analysis aborts the server on deeply nested input under the scan byte limit. |

**Decision: closure blocked.** Keep Plan 034 in progress for the three
findings above. The seven positive paths and the earlier fix probes remain
verified. Recheck the original cases and their positive controls after fixes.

## Review Fix Cycle 1, 2026-12-06

Fixes for the three blockers of the independent review above, made on `dev`
after `9037b14` by the executing agent. The independent recheck the review
asks for is still open.

### Findings and resolutions

| Finding | Reproduced before the fix | Resolution |
| --- | --- | --- |
| P1: Swift treats targets with omitted sources as closed | ReleaseSafe build of `9037b14`: `swift run` printed `107`; MCP returned a current fact from `Box.run` to the zero-argument `pick` in `More.swift` | The scan records every directory the exclusion policy skipped (`SourceScan.omitted_directories`) and whether the unit budget ran out. The source-state identity hashes the skipped paths (`semidx-source-state-v2`, ADR 014 D2 amendment), so creating one is a source change. `swift_modules` keeps the paths the last scan did not ingest, skipped directories and diagnostic paths. A scope stays open when one lies below its directory with no hidden segment, when a manifest-named one lies at or above it, or when the unit budget ran out. A change wakes the readers of the affected scope and package keys (ADR 022 section 1, Probe E). |
| P1: Swift ignores manifest side effects inside `.package(...)` | `swift run` printed `99`; MCP returned a current fact to `More.swift` | `conventionalManifest` reads dependency calls like the rest of the manifest. Only a `path:` argument with a plain string literal value is exempt (ADR 022 section 1, Probe D). |
| P2: Clojure metadata scanning exhausts the stack | The 256,031-byte reproduction aborted with SIGABRT in `hasMeta`, by default and with `--clojure-closed-root .` | `hasMeta` stops at the frontend's `max_depth` of 64 and treats a deeper form as metadata, so the surface is withheld rather than read in part. |

The Clojure closed root had the P1 gap too: it was blocked only by a scan
diagnostic inside it. It is now also blocked by a skipped directory or a spent
unit budget. A Probe G oracle on Clojure 1.12.6 narrowed the rule so that
`.git` does not block every `.` root. A task-owned nREPL 1.6.0 on port 7890 ran
with the probe root on the classpath, and was stopped and verified gone
afterwards. `root-resource` writes every `.` of a namespace as `/` and every
`-` as `_`. `(require '.git.x)` therefore looks for `/git/x.clj`, `(require
'demo..cache.x)` for `demo//cache/x.clj`, and `(require 'zig-out.y)` for
`zig_out/y.clj`, and none of them loads the file present at `.git/x.clj`,
`demo/.cache/x.clj`, or `zig-out/y.clj`. A gap blocks the root only where a
`require` can reach, which means no segment below the root starts with `.` or
contains `-` (ADR 028 amendment). Kotlin closed roots may have the same gap. That
is not reproduced and is recorded as
[Follow-up 030](../followups/030_kotlin_closed_root_skipped_directories.md).

The Swift frontend's declared `coverage_note` predated ADR 022 and named only
the single-unit rule. It now names the target-scope rule and its scan-coverage
condition. The MCP preview does not expose that note: `semidx_health` lists
only parser availability per language. Exposing analysis rules through MCP is
the newer
[MCP capability discovery requirement](../../SPEC.md#mcp-capability-discovery),
which this cycle does not implement. For people, the rules are documented in
the [capability matrix](../spec/capability_matrix.md#swift), and every
unresolved call names its reason.

### Tests and mutation checks

New tests:
- discovery records skipped directories where it meets them, and sets
  `units_exhausted`;
- the identity changes with a skipped directory, independent of its order,
  and both pinned vectors are recomputed for v2;
- `gapAffectsScope` and `mayHideResource` unit tables;
- six Swift target-scope cases: the review's overload under `build`, a hidden
  `.build`, a skipped directory in another target and at the package root, a
  literal dependency path, a code-running dependency argument, and a
  non-literal dependency path;
- a Swift edit-history parity test over an empty skipped directory, its
  contents, hiding it, removing it, a symbolic link in the target, and the two
  manifest shapes;
- five Clojure alias cases: a provider deeper than the surface is read, and
  skipped directories that a `require` can reach, that are hidden, that are
  hyphenated, or that lie outside the root;
- Clojure parity steps for a skipped directory that is created, renamed out
  of `require`'s reach, renamed back, and removed;
- the review's 128,000-deep form, indexed by default and with the closed root.

Each mutation below was applied alone. `zig build test` failed in each case,
naming the expected tests:

| Mutation | Failing tests |
| --- | --- |
| Swift coverage ignored in `contextFor` | target-scope table (overload under `build`), coverage parity |
| Coverage change wakes no reader | coverage parity, step "an empty excluded directory created in the target" |
| Dependency call subtree skipped again | target-scope table (code-running argument), coverage parity |
| Unbounded `hasMeta` | Clojure table (deep provider); the 128,000-deep test terminated with SIGABRT |
| Clojure ignores skipped directories | Clojure table and parity (reachable skipped directory) |
| Clojure gaps not filtered by `require` reach | `mayHideResource` table, Clojure table and parity (hidden, hyphenated) |
| Identity omits skipped directories | identity test |
| Scanner records nothing | discovery tests, Swift table and parity, Clojure table |

### Replay on the fixed tree

One ReleaseSafe build of the fixed tree was used (`semidx-mcp` SHA-256
`40a85c59686524486c7e3170806f6db648e079c33931b401419456c336626c5a`). It was
built before the `coverage_note` text changed, and that text does not affect
analysis.

- **Review reproductions.** The P1 `build` case and the P1 dependency-closure
  case are now `unresolved`. The first names "the scan did not ingest
  `Sources/Core/build`"; the second names a custom layout. The P2 file exits
  0 in both startup modes.
- **Positive controls.** Without `build/`, and with `.package(path:
  "Dependency")`, each run of `swift run` printed `41`, and MCP returned a
  current fact to `More.swift`. For the Clojure fixture copy, MCP returned a
  current fact to `demo/provider.clj` with the deep file present.
- **Long-lived server against a fresh process.** At every step the call
  matched a fresh process. The Swift steps:
  - `mkdir Sources/Core/build`, then the overload added;
  - the directory renamed to `.build` and back, then removed;
  - `build` created at the package root and in another target;
  - a symbolic link added to the target and removed;
  - the manifest switched to the closure and back.

  The Clojure steps were `demo/target` and `node_modules` created and
  removed.
- **The seven Stage 3 paths.** Each returned `found` with current facts from
  its own frontend. The call sites matched Stage 3: Java
  `SingleRouterChain.java:289` (3 hops, 73 candidates), Kotlin `Callers.kt:51`,
  Python `consumer.py:3`, Elixir `lib/service.ex:8`, Zig `session.zig:44`,
  Swift `Sources/Core/Box.swift:6`, and Clojure `demo/caller.clj:4`.
- **Provider withdrawal and recovery.** Swift and Clojure each gave `found`,
  then `unresolved` with the Stage 3 reasons, then `found` again. Every server
  exited 0, and each fixture copy still equals its committed fixture.

### Verification

| Command | Result |
| --- | --- |
| `./scripts/check-zig-version.sh` | Zig 0.17.1 matches |
| `zig fmt --check build.zig src tests` | pass |
| `zig build test-core test test-mcp --summary all` | 28/28 steps succeeded |
| `zig build preview-gate` | exit 0 |
| `./scripts/check-plan-status.sh --check`, `./scripts/check-register-status.sh --check`, `./scripts/check-readme-stewardship.sh --all` | no drift |
| `wc -l MEMORY.md RULES.md` | 349 and 178 |

## Independent Recheck Of Fix Cycle 1, 2026-12-06

Reviewed `79a4687` using a ReleaseSafe build from `ea6c00c`, which has the
same runtime and tests. Reproduced the newly identified defects with a
separate ReleaseSafe build of the parent revision `9037b14` as well.

### Open Finding

**P1 — Swift treats a target with build-tool-generated source as closed.**
[`conventionalManifest`](../../src/frontends/swift.zig#L897) accepts
`plugins:` on a target. [`contextFor`](../../src/frontends/swift_modules.zig#L364)
then reads the checked-in target units as the complete member lookup surface.
In a local package, attach a build tool plugin with
`.executableTarget(name: "Core", plugins: [.plugin(name: "Generate")])`.
The plugin returns a build command that writes `Generated.swift` to its work
directory and declares it as an output. The generated file contains
`extension Box { func pick() -> Int { 107 } }`. The visible `More.swift`
defines `extension Box { func pick(_ value: Int = 0) -> Int { 41 } }`, and
`Box.run()` invokes `pick()`. SwiftPM 6.4.2 runs the package and prints `107`.
MCP publishes a current `CALLS` fact to `More.swift`, with the same result
from an incremental sync after attaching the plugin and from a fresh server.
Disabling the plugin prints `41` and the indexed declaration is then correct.
This reproduces on `9037b14` and `79a4687`. It is an existing defect exposed
by this review. Treat a manifest that can attach a build-tool plugin as
custom under ADR 022 and exercise the attach and detach edit with a fresh
index and the SwiftPM oracle.
[SwiftPM build tool plugins](https://docs.swift.org/latest/documentation/packagemanagerdocs/writingbuildtoolplugin/)

### Disposition Of The Three Original Findings

| Finding | Decision | Root cause | Before and after | Neighboring counterexample | Positive control |
| --- | --- | --- | --- | --- | --- |
| Swift omitted target sources | fixed | 2. `SourceScan.omitted_directories` now reaches target coverage and the source identity. | 2. Original review showed a current wrong target. A SwiftPM overload in `Sources/Core/build` now prints `107` and MCP withholds the fact, naming the scan gap. | 2. The coverage test keeps another target's skipped directory outside this scope. | 2. Removing `build` restores the fact. A fresh server agrees on each state. |
| Swift dependency argument side effects | fixed | 2. The manifest walk examines argument expressions and exempts only a plain dependency `path:` literal. | 2. The local path closure mutates `core.exclude`. SwiftPM prints `99` and MCP reports a custom manifest. The original review recorded a wrong target on this form. | 2. The suite rejects a non-literal dependency path. | 2. The literal path compiles, prints `41` and retains the correct fact, with fresh-server parity. |
| Clojure unbounded metadata walk | fixed | 2. The metadata walk uses the frontend depth bound and withholds a deeper surface. | 2. Original review recorded SIGABRT. A vector nested 128,000 times starts and exits 0 in both default and closed-root modes on the fixed binary. | 2. The deep-provider test withholds a cross-file fact. | 2. A plain provider still resolves with a deep sibling. Clojure 1.12.6 returns `provider:7` in the local oracle. |

### Related Evidence

- The known Kotlin gap is confirmed on `9037b14` and `79a4687` and remains
  tracked by [Follow-up 030](../followups/030_kotlin_closed_root_skipped_directories.md).
  With a second `demo.pick()` under `build/`, `kotlinc-jvm 2.4.21` reports
  overload ambiguity. The synchronized preview still emits a current fact
  to the visible `Provider.kt`. A directory argument to `kotlinc` also
  finds the conflicting declaration under `.cache` and `.git`.
- `semidx_health` with `detail: "full"` does expose the updated Swift
  `coverage_note`. The effective Clojure configuration remains undiscoverable
  there. On the same fixture its language status matches in both modes, while
  the alias call changes from `unresolved` to `fact` when `--clojure-closed-root .`
  is enabled. This is a separate gap under
  [MCP capability discovery](../../SPEC.md#mcp-capability-discovery).
- The Clojure oracle loaded `demo.build.extra` from a skipped directory. MCP
  withheld the alias fact until the directory moved to `demo/.git`, and fresh
  indexing agreed. Existing listening JVM endpoints were checked before starting
  a task-owned nREPL in the isolated fixture. The task-owned process was stopped
  and reaped after the checks.
- Zig 0.17.1, `zig fmt --check build.zig src tests`, and the plan and register
  checks passed. `zig build test-core test test-mcp preview-gate --cache-dir
  <empty> -Dtree-sitter-prefix=/opt/homebrew/opt/tree-sitter -j5 --summary all`
  exited 0 with 42 of 42 steps, 534 tests passing, and two expected skips.
  This recheck focused on the fixes and adjacent cases. The
  earlier seven-row replay remains the Stage 3 evidence.

| Criterion | Score | Evidence |
| --- | --- | --- |
| Semantic correctness | 0 | The SwiftPM plugin fixture selects a different declaration from the current `CALLS` fact. |
| Supported coverage | 2 | Swift literal dependency and Clojure alias controls still acquire the cross-file facts. |
| Incremental equivalence | 2 | Swift coverage, dependency and plugin changes matched a fresh index. The Clojure gap and recovery checks also matched. |
| Failure handling | 2 | Both Clojure startup profiles tolerate the original depth, and scan gaps withhold exact calls within the verified scope. |

**Decision: closure blocked.** The three original findings are verified as
fixed. Keep Plan 034 `in_progress` pending the Swift build tool plugin fix
and its independent recheck.

The plan and this log stay `in_progress` until an independent reviewer
rechecks these fixes and accepts closure.

## Independent Recheck Of Fix Cycle 2 And Closure, 2026-12-06

Reviewed `33d3f69`. Independently ran Apple Swift 6.4.2 against a local package
with both an attachable plugin and a plain member in `More.swift`. Replayed it
with the ReleaseSafe fix binary and the exact `0.1.0-preview.5` archive binary
from `0a1af6b`. The archive binary SHA-256 is
`e8ddd7ab9ab31a25f4bfed9af7061a0a274c4a1db418b853db7a2e7ab14a7d20`.

| Finding | Decision | Root cause | Before and after | Neighboring counterexample | Positive control |
| --- | --- | --- | --- | --- | --- |
| SwiftPM plugin-generated overload | fixed | 2. `plugins` now excludes the manifest from target-scope resolution. | 2. The earlier oracle prints `107` and the previous binary points to `More.swift`. The fixed binary gives `unresolved` before and after reattachment. | 2. `unsafeFlags` can also add an unindexed source and now opens the scope. The compiler selects `Core.Box.pick()` and the linker reports the missing symbol. | 2. A declared but detached plugin prints `41` and restores the correct `More.swift` fact. A fresh process matches on every step. |

The visible-source control, excluded `build` overload, literal package
dependency path, and dependency argument with a closure also reproduced
their expected outcomes. The archive binary returned the seven frozen paths
as current facts. The Swift and Clojure provider withdrawal and recovery
sequences agreed with a fresh process.

| Language | Hops | Reproduced call site |
| --- | --- | --- |
| Java | 3 | `SingleRouterChain.java:289` on Dubbo `df9c5e1` |
| Kotlin | 1 | `Callers.kt:51` |
| Python | 1 | `consumer.py:3` |
| Elixir | 1 | `lib/service.ex:8` |
| Zig | 1 | `session.zig:44` |
| Swift | 1 | `Sources/Core/Box.swift:6` |
| Clojure | 1 | `demo/caller.clj:4` |

`./scripts/check-zig-version.sh` reported Zig 0.17.1. `zig fmt --check
build.zig src tests` passed. The fresh-cache `zig build test-core test test-mcp
preview-gate -Dtree-sitter-prefix=/opt/homebrew/opt/tree-sitter -j5 --summary all`
passed 42 of 42 steps with 534 tests passing and two expected skips.

| Criterion | Score | Evidence |
| --- | --- | --- |
| Semantic correctness | 2 | SwiftPM plugin and compiler flag probes both withhold the exact target. |
| Supported coverage | 2 | All seven frozen paths and the detached plugin control reproduce. |
| Incremental equivalence | 2 | Plugin attach, detach and reattach, and both provider withdrawal and restoration histories, match fresh indexing. |
| Failure handling | 2 | Scan gaps withhold facts, and the deep Clojure input starts and exits normally in both modes. |

**Decision: closure accepted.** Accepted runtime revision `33d3f69`, with
the packaged replay from `0a1af6b` and two completed fix cycles. The Kotlin
scan completeness gap remains open in [Follow-up 030](../followups/030_kotlin_closed_root_skipped_directories.md).
Keep the affected Kotlin root open when it overlaps an omitted directory and
surface the path in the reason. A narrower explicitly configured source root
can still qualify on a complete scan. The independent Clojure MCP capability
discovery gap remains recorded above.

## Review Fix Cycle 2, 2026-12-06

Fixes the open finding of the recheck above, made on `dev` after `5faa8b3` by
the executing agent. An independent recheck is still required.

### Finding and resolution

| Finding | Reproduced before the fix | Resolution |
| --- | --- | --- |
| P1: Swift treats a target with build-tool-generated source as closed | ReleaseSafe build of `79a4687`: with `swift-tools-version:6.0`, `swift run` printed `107` and MCP returned a current fact to `pick(_:)` in `More.swift` | `plugins` joins the names that make a manifest `custom` (ADR 022 section 1, Probe B). Declaring a plugin target without attaching it stays `conventional`. |
| Neighbor found in this cycle: `unsafeFlags` can hand the compiler more sources | Without a plugin, `swiftSettings: [.unsafeFlags(["<abs>/Extra/Gen.swift"])]` made the type checker select `Box.pick()` from that file: the link failed on the undefined symbol `Core.Box.pick() -> Swift.Int`, referenced from `Core.Box.run()` | `unsafeFlags` joins the same names (Probe U). |

### Tests and mutation checks

- Target-scope table:
  - an attached build tool plugin and `unsafeFlags` are `custom`;
  - a plugin target declared but not attached keeps the fact.
- Coverage parity test: attaching the plugin and detaching it again each
  match a fresh index.
- Mutations, each applied alone, made `zig build test` fail on the expected
  tests:

  | Mutation | Failing tests |
  | --- | --- |
  | `plugins` admitted | the table case and the parity step "a build tool plugin attached" |
  | `unsafeFlags` admitted | the table case |

### Replay

One ReleaseSafe build of the fixed tree was used (`semidx-mcp` SHA-256
`87b48d3d54eb8c0de577c82897ad6d72ff878f95f09abc9715a5cca132d3450f`). The
plugin probe was run in one long-lived server, with each step compared against
a fresh process:

| Step | `swift run` | Long-lived server | Fresh process |
| --- | --- | --- | --- |
| Plugin attached | `107` | `unresolved` (custom layout) | same |
| Plugin detached | `41` | fact to `More.swift` | same |
| Plugin attached again | `107` | `unresolved` | same |

The `unsafeFlags` probe is `unresolved` with a custom layout. The first fix
cycle's `build/` and dependency-closure repros stay `unresolved`. The Swift
fixture path still returns `found`, with its fact at `Sources/Core/Box.swift:6`.

### Verification

| Command | Result |
| --- | --- |
| `zig fmt --check build.zig src tests` | pass |
| `zig build test-core test test-mcp --summary all` | 28/28 steps succeeded |
| `zig build preview-gate` | exit 0 |

The plan and this log stay `in_progress` until an independent reviewer
rechecks these fixes and accepts closure.
