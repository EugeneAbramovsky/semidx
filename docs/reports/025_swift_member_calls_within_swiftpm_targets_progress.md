---
title: "Swift member calls within SwiftPM targets progress"
doc_type: "progress_log"
lifecycle: "completed"
status: "completed"
agent_action: "historical_reference_only"
updated: "2026-12-06"
---

# 025: Swift Member Calls Within SwiftPM Targets Progress

Progress log for
[Plan 025](../plans/025_swift_member_calls_within_swiftpm_targets.md) and
[ADR 022](../adr/022_swift_member_calls_within_swiftpm_targets.md). Plan 025
is delivered as Stage 1 of
[Plan 034](../plans/034_cross_file_call_paths_for_all_preview_languages.md).

## Preconditions And Plan Readiness Gate, 2026-12-06

| Item | State |
| --- | --- |
| Starting commit | `b77f2bd` on `dev`, clean working tree |
| ADR 022 | `accepted` in its frontmatter and in the [register](../adr/README.md), by the operator in `cbafa4a` |
| Toolchain | Zig 0.17.1 matches the pin; local `swift` is Apple Swift 6.4.2 (`swiftlang-6.4.2.1.9`), the toolchain of ADR 022's probes |
| Overlapping edits | None in the working tree |

No hard fail remains. The start rule holds, the stages name their outputs and
commands, and the stop rule of Stage 1 decides how to treat a construct the
labels cannot express.

## Stage 1: Amended Condition 2 And Module Surface Recording, 2026-12-06

Status: **completed**.

### What changed

`src/frontends/swift.zig`, producer version `plan-025+ts-abi{N}`, roles
`extension`, `typealias`, and `package` added to the capabilities:

- `extension` entities, one per normalized header per unit. The name is the
  extended type without whitespace; the identity signature is the header:
  that type, `:` and its inheritance clause, and its `where` clause. Blocks
  with the same header merge, the first block is the evidence, and a callable
  signature collision across merged blocks withholds both and lists the name
  in `swift.members`. Labels `swift.extended` and `swift.supertypes`.
- Direct `func` members of extensions are `method` definitions contained by
  the extension. Their calls are recorded and stay unresolved under ADR 018,
  with the reason that the caller is declared in an extension.
- `typealias` entities at file scope and as direct members of covered types
  and extensions, with `swift.aliased`.
- The `package` entity of a `Package.swift` unit with `swift.target_layout`.
- `swift.members` and `swift.member_scope` on every covered type and
  extension, and `swift.file_scope` on every Swift entity.
- `confirmed_absence` only for a unit that records no entity and whose file
  scope is closed. An open file scope also adds one `unsupported_construct`
  diagnostic naming the first hazard.

List values are sorted, deduplicated, comma-separated strings, as the
Python frontend does; an empty list is the empty string.

### Decisions inside ADR 022's boundary

| # | Decision | Why |
| --- | --- | --- |
| S1-1 | An extension member's `container_path` is `extension <header>`. | A type's own method and an extension method of the same name and signature would otherwise share identity in one unit. A header edit then also changes the members' identities, which reconciliation reports as identity loss. |
| S1-2 | An extension member's `swift.access` is its effective access: the narrower of its own modifier and its block's, with a `private` block meaning `fileprivate`. | Blocks with different access modifiers merge under one header, so the block's access must travel with each member. ADR 022 rule 5 depends on it: a member of `private extension` in another file is invisible (Probe O). |
| S1-3 | The manifest reads `conventional` only when exactly one `Package(...)` construction exists in the file and no identifier `path`, `sources`, or `exclude` appears anywhere outside `.package(...)` calls. | `Target.path` and `sources` are mutable properties, so `package.targets[0].path = ...` changes the layout without an argument label. Reading the names anywhere over-approximates both forms. A second `Package(...)` construction may be the registered one. |
| S1-4 | `var package`, a missing or empty `name:`, and an interpolated name record no `package` entity. | ADR 022 admits only `let package = Package(name: "<literal>", ...)`. |
| S1-5 | Two more hazards open the file scope: a `typealias` that is not recorded as an entity (in a nested type, a function body, between `#if` and `#endif`, or withheld for a collision), and a file-scope type-name collision. | Stage 1 stop rule. The alias over-approximation of rule 3 can only see recorded typealiases, and a withheld type could hide a second declaration of `T` from rule 2. Both err toward fewer facts. |

Observed coverage cost, not changed: `@testable import` carries an attribute
outside the allowlist, so under ADR 022 section 2 it opens the file scope of
every test file that uses it, and with it the `Tests/<X>` target scope. Probe Q
was not run for `testable`, so D4 keeps the allowlist as ADR 022 has it.

Grammar shapes recorded for later stages: `;` between members of a type body
parses as an `ERROR` node, so such a unit fails analysis; a `typealias`
writes its name and its aliased type under the same field name `name`, so the
aliased side is read after the `=` token.

### Tests

Frontend tests live beside the existing Swift tests in
`src/frontends/swift.zig`; the identity edits need a graph and live in
`src/frontends/root.zig`.

| Matrix row | Test |
| --- | --- |
| Amended condition 2 | Existing `Swift calls stay unresolved outside a closed private class or struct` and `Swift built-in attributes on other members keep a closed type's facts`; new `Swift member scope opens on attributes and freestanding macros (ADR 022 sections 2 and 3)` |
| Manifest layout | `Swift reads a Package.swift package binding and its target layout (ADR 022 section 1)`: two conventional manifests including `.package(path:)`; `path:`, `sources:`, `exclude:`, `#if`, two bindings, a later `.path` assignment and a second construction read `custom`; a non-literal, interpolated, or `var` binding and no binding record no entity; another file name is not a manifest; a parse error records nothing |
| Surface entities | `Swift records merged extensions, their methods, and typealiases with module-surface labels (ADR 022 section 2)`, and `Swift extension identity survives body edits and block reordering, and a header edit is identity loss (ADR 022 section 2)` |
| File-scope closure | `Swift file scope is closed only without hazards, and confirmed absence needs a closed scope (ADR 022 section 2)` |

`tests/vertical_slice_test.zig` `Swift SwiftPM-shaped indexing records
closed-type facts and never resolves calls across files` now expects the
manifest's `package` entity, `conventional`, in place of its confirmed
absence. The updated test in `src/frontends/swift.zig` expects the extension
and its method that were previously unsupported.

### Verification

| Command | Result |
| --- | --- |
| `./scripts/check-zig-version.sh` | Zig 0.17.1 matches |
| `zig fmt --check build.zig src tests` | pass |
| `zig build test-core -Dgrammars-dir=/nonexistent -Dtree-sitter-prefix=/nonexistent --summary all` | 6/6 steps succeeded |
| `zig build test --summary all` | 26/26 steps, 388/389 tests passed, 1 skipped (the existing skip) |

## Stage 2: Target-Scope Projection And Cross-File Facts, 2026-12-06

Status: **completed**.

### What changed

- `src/frontends/swift_modules.zig` (new): the nearest-manifest and
  `Sources/<X>` / `Tests/<X>` scope derivation, the manifest's layout, the
  closure of the other units of the scope, and their file-scope types,
  extensions, typealiases, and methods, all read from current facts and
  labels. It also keeps the reader hints Stage 3 uses: `pkg` keys for every
  directory above a reader, the reader's `scope` key, and `name` keys for the
  type, extension, and alias names it may ask about.
- `src/frontends/swift.zig`: `swift.Context`, the rule of ADR 022 section 4
  beside the ADR 018 rule, `.external` targets, and a `DraftDependency` on
  the manifest, on a unit that keeps the scope open, and on every unit whose
  type, extension, or typealias the rule read. A fact names its rule in its
  method text.
- `src/frontends/root.zig`: the Swift context and the reader hints, wired as
  the Elixir context is.
- `src/core/graph.zig`: decision D3 needed one read-only accessor,
  `Graph.unitDiagnostics`, to read whether a unit with no Swift entity
  reported `confirmed_absence`. It adds no kind, field, or write path.

### Decisions inside ADR 022's boundary

| # | Decision | Why |
| --- | --- | --- |
| S2-1 | A function or method that carries any attribute records `swift.attributed = true`. | Rule 6 requires no attribute on the target, and the rule may read another unit only through graph facts and labels. |
| S2-2 | A package directory that also holds a `Package@swift-*.swift` unit gives no target scope. | SwiftPM may read a version-specific manifest instead of `Package.swift`, and the indexer does not know the tools version. |
| S2-3 | A method of an extension with a `where` clause counts as a competitor but is never a target. | Its availability depends on a constraint the rule does not evaluate. |
| S2-4 | A method of `extension <X>.T` is a target only when `<X>` is the scope's target name and the scope declares no file-scope type or typealias named `<X>`. Any other qualified extension that may extend `T` only competes. | Probe M shows a module-qualified extension naming the type; a type named like the module would be found first, and another qualifier may name a nested type. |
| S2-5 | A call between `#if` and `#endif` inside a body is unresolved with its own reason, read from the order of the body's siblings, for both rules. | Rule 6. The ADR 018 rule already refused it through the unit-wide `#if` condition; the reason is now specific. |
| S2-6 | A file-scope typealias named `T` counts as a second declaration of `T`. | Rule 2 requires exactly one declaration; an alias of that name is a redeclaration the rule does not follow. |
| S2-7 | A unit of the scope that is pending, stale, or failed keeps the scope open, and its reader depends on it. | Rule 1. The dependency makes `Upkeep` reanalyze the reader when that unit is analyzed later in the same batch. |

### Tests

| Matrix row | Test |
| --- | --- |
| Target scope | `Swift target scopes resolve member calls across the files of one SwiftPM target (ADR 022 sections 1 and 4)`: `Sources/<X>`, `Sources/<X>/sub`, and `Tests/<X>` resolve; no manifest, a custom manifest, a custom nearest manifest inside a conventional one, a version-specific manifest, `src/<X>`, and a file directly in `Sources/` give no scope |
| Cross-file facts | The same test: a type and its extension in another file, a class, a module-qualified extension, `self.` and `Self.`, a caller in an extension, each with the `.external` target's provider dependency checked; and the unresolved negatives for a type declared twice, a conforming extension, an attributed extension member, an alias chain, an overload in another file, a conditional member, a private member and a private extension in another file, an enum, an actor, an undeclared extended type, another target, another qualifier, a constrained extension, a call between `#if` and `#endif`, a zero-entity hazard unit, an open file scope, and a unit that does not parse |

`Swift SwiftPM-shaped indexing records closed-type facts and settles
target-scope calls as providers change` replaces the test that asserted no
call resolves across files. Its overloaded `helper` stays unresolved while
another file's extension declares a second `helper`, and becomes a fact once
an edit removes that extension; the edit reanalyzes the reader through its
dependency.

### Verification

| Command | Result |
| --- | --- |
| `./scripts/check-zig-version.sh` | Zig 0.17.1 matches |
| `zig fmt --check build.zig src tests` | pass |
| `zig build test-core -Dgrammars-dir=/nonexistent -Dtree-sitter-prefix=/nonexistent --summary all` | 6/6 steps succeeded |
| `zig build test --summary all` | 26/26 steps succeeded |

Residual risk: the projection lists the graph's live units once per analysis
of a Swift unit that has a manifest above it, so a large Swift repository pays
that walk per unit. It is a measurement question for Stage 4, not a
correctness one.

## Stage 3: Invalidation, 2026-12-06

Status: **completed**.

### What changed

- `swift_modules.aspectsOf`: what a unit exposes, filed under the reader hint
  key it can change. A manifest (`Package.swift` or `Package@swift-*.swift`)
  is filed under the `pkg` key of its directory and of every directory above
  it, with its layout. Any other unit with a scope is filed under its `scope`
  key when it keeps the scope open, and with each typealias; and under the
  `name` key of each file-scope type and of each name an extension's extended
  type writes, with the labels and methods the rule reads.
- `src/root.zig` `Upkeep`: Swift aspects are captured before and after every
  removal and analysis, every changed key is noted with its step, and the
  readers hinted under it are owed a reanalysis in the first round and in
  every later round. `recordRenames` takes the keys a moved Swift unit leaves
  behind and adds the keys it lands on.
- A Swift move within one directory is a relocation when the unit becomes or
  stops being a manifest (`swiftManifestMoved`), because that changes what the
  frontend records and which package the directory has.

Every reader hints the `pkg` key of every directory above it, so a manifest
change reaches every Swift unit below the root of that manifest's ancestors.
That is broader than needed and errs toward reanalysis; manifest edits are
rare.

### Tests

| Matrix row | Test |
| --- | --- |
| Incrementality | `Swift target-scope calls after provider, manifest, hazard, move, and parse edits equal a fresh index (ADR 022 section 5)`: one edit history over an extension added, edited with an overload, made private, removed, and restored; a hazard unit added and removed; the manifest made custom and back; the extension moved to another target and back into a subdirectory; the provider's parse broken and restored; and an extension through a newly added alias. After every step every current Swift call, by caller path, name, call-site byte, and target path and name or designator and explanation, equals a fresh index of the same files. |

Before and after: with the Swift reader wake-up in `Upkeep` disabled, the
same test fails at the step "extension added", because the reader that never
depended on the new unit keeps its unresolved call. With it enabled, every
step passes.

### Verification

| Command | Result |
| --- | --- |
| `zig fmt --check build.zig src tests` | pass |
| `zig build test-core -Dgrammars-dir=/nonexistent -Dtree-sitter-prefix=/nonexistent --summary all` | 6/6 steps succeeded |
| `zig build test --summary all` | 26/26 steps, 272/273 tests passed, 1 skipped (the existing skip) |
| `zig build test-mcp --summary all` | 15/15 steps succeeded |

## Stage 4: End-To-End Proof, Documentation, And Closure, 2026-12-06

Status: **completed**.

### Fixture and compiler evidence (D5)

[`fixtures/swift-target-scope/`](../../fixtures/swift-target-scope/) is a
SwiftPM package with library target `Core`, executable target `Tool`
depending on it, and test target `CoreTests`, holding positive and negative
twins. It has no package dependencies, so nothing is fetched.

A copy built with `swift build --disable-sandbox --build-tests` on Apple Swift
6.4.2 (`swiftlang-6.4.2.1.9`): `Build complete!`, with only linker search-path
and deployment-target warnings. `swift run --disable-sandbox --skip-build
Tool` printed `41 box 41 7 1 tool-ext`:

| Call | Printed | semidx |
| --- | --- | --- |
| `Box.run` → `pick` in `Sources/Core/sub/More.swift` | `41` | fact, external target |
| `Box.label` → `describe` in `extension Core.Box` | `box` | fact |
| `extension Box` `total` → `run` in the type body | `41` | fact |
| `Box.peek` → `secret`: the member in `Hidden.swift` is `private`, so the global in `Globals.swift` is called | `7` | unresolved, private to another file; no call to the global |
| `Shelf.fill` → `put`: another file's extension declares `put()` and `put(_:)` | `1` | unresolved, more than one member |
| `Tool`'s `extension Box` `pick` → `relabel`: `Box` is another target's type | `tool-ext` | unresolved, no file-scope `Box` in that scope |

`Probe.check` → `value` in `Tests/CoreTests` compiled with `--build-tests`
and is a fact. The end-to-end test `Swift SwiftPM fixture package resolves
target-scope calls end to end (Plan 025 Stage 4)` asserts exactly these four
facts and three unresolved reasons over a fresh index of the fixture.

### Manual `semidx-mcp` run

A ReleaseSafe build of the working tree on `86aaf8f`, over stdio with the
Plan 034 replay procedure, on `fixtures/swift-target-scope`: 12 units, all
`current`, `in_sync`. `Sources/Core/Box.swift` `run` (lines 5-7) to
`Sources/Core/sub/More.swift` `pick` (lines 2-4) returned `found`, 1 hop,
1 candidate, call site line 6, `fact`, `current`, producer `frontend.swift`.
`Box.peek` to `Globals.swift` `secret` returned `no_path` citing the
unresolved `secret` call ("the only method named `secret` is private to
another file, so lookup from this file passes it by").

## Closure Review, 2026-12-06

Reviewed scope: commits `bf2f4df`, `9392286`, `86aaf8f` and the Stage 4
working tree, against ADR 022, Plan 025, and SwiftPM's observed behavior.
Self-review by the executing agent; no independent reviewer was run.

| # | Finding | Evidence | Disposition |
| --- | --- | --- | --- |
| R1 | Confirmed, P1: hidden files and directories joined a target scope, so an extension in `Sources/Core/.More.swift` could be a call's target although SwiftPM never compiles it. With a global of that name the real call goes to the global, a false fact. | Probe H in ADR 022 | **Fixed**: `scopePath` gives no scope to a path with a hidden segment from `<X>` on, so the unit neither has a scope nor counts in one. Tests: hidden file and hidden directory cases in the target-scope table. |
| R2 | Confirmed, P1: `resources: [.copy(...)]` or `.process(...)` takes a directory's Swift files out of compilation, while the manifest still read `conventional`. | Probe S in ADR 022 | **Fixed**: `resources` joins `path`, `sources`, and `exclude` as a custom-layout name. Tests: the manifest test and the target-scope table. |
| R3 | Confirmed, P2: a `Package.swift` inside a target directory was taken to carve its directory out of the target, but SwiftPM compiles it and its directory as sources of the enclosing target. Such a target does not build, so the risk was facts about code that cannot compile. | Probe P in ADR 022 | **Fixed**: such a manifest keeps the enclosing scope open and is its blocking dependency. Test: nested manifest case in the target-scope table. |

The three findings change ADR 022's rule in the direction of fewer facts. Per
Plan 025's start rule, ADR 022 section 1, its planned checks, and its evidence
are revised in the same change; the readiness gate was reapplied to the
narrowed rule with no hard fail. Before and after: with each fix reverted on
its own, its named case fails (hidden: "an extension in a hidden file";
nested: "a manifest nested inside the target directory"; resources: the
manifest test and "a manifest with resources"), and with all three in place
every test passes.

| Criterion | Score | Evidence |
| --- | --- | --- |
| Semantic correctness | 2 | Fixture runtime output matches every fact and negative; Probes H, S, P drive the three boundaries |
| Supported coverage | 2 | Same-unit ADR 018 tests unchanged; cross-file, subdirectory, qualified, `self.`/`Self.`, extension-caller, and test-target facts |
| Incremental equivalence | 2 | The Stage 3 edit history equals a fresh index at every step; the wake-up mutation fails it |
| Failure handling | 2 | Not-current, failed, open, and unknown units keep the scope open with a dependency; `preview-gate` honest-degradation passes |
| Root cause (R1-R3) | 2 | Each traced to a SwiftPM source-selection rule by a probe |
| Before and after | 2 | Per-fix revert fails its case |
| Neighboring counterexample | 2 | Visible file, `.package(path:)`, and outer conventional manifest still resolve |
| Positive control | 2 | All seven positive table cases and the fixture facts |

Decision: **accepted** at this revision after 1 fix cycle.

## Closure Verification, 2026-12-06

| Command | Result |
| --- | --- |
| `./scripts/check-zig-version.sh` | Zig 0.17.1 matches |
| `zig fmt --check build.zig src tests` | pass |
| `zig build test-core -Dgrammars-dir=/nonexistent -Dtree-sitter-prefix=/nonexistent --summary all` | 6/6 steps succeeded |
| `zig build test --summary all` | 26/26 steps, 391/392 tests passed, 1 skipped (the existing skip) |
| `zig build test-mcp --summary all` | 15/15 steps succeeded |
| `zig build preview-gate` | exit 0; 48 hard passes, no hard failure. The `failed command:` lines it prints are the Zig runner's stderr headers for its recovery-injection tests, as earlier logs record |
| `./scripts/check-plan-status.sh --check`, `./scripts/check-register-status.sh --check`, `./scripts/check-readme-stewardship.sh --all` | no drift |
| `wc -l RULES.md MEMORY.md` | 174 and 341 |

## Drift Control At Closure

| Owner | State |
| --- | --- |
| [Capability matrix](../spec/capability_matrix.md#swift) | Swift section rewritten for ADR 022, including the review narrowing and invalidation |
| `SPEC.md` | Implemented-slice row added |
| `MEMORY.md` | Swift bullets updated; compressed from 390 to 341 lines by replacing detail with links |
| `GLOSSARY.md` | "target scope" added |
| [Follow-up 026](../followups/026_swift_module_and_extension_resolution.md) | Narrowed to what remains, index row updated |
| ADR 018 | "Consequences" links to ADR 022 |
| ADR 022 | Revised for R1-R3 with Probes H, S, P |
| `CORE.md`, `CONFORMANCE.md`, constitution | Unchanged: no kind is admitted, `CALLS` keeps its meaning, the scenarios cover resolution and fresh-index parity |

## Definition Of Done

1. ADR 022 is accepted; Plan 025 and this log are `completed` with no status
   or register drift.
2. Every matrix row names a passing test above; `test-core` parser-free,
   `test-mcp`, and `preview-gate` pass.
3. The fixture's `swift build` output is recorded above.
4. No approximate assertion, shared-core kind, scan-policy change, or non-null
   `semantic_contract_version` is introduced. `Graph.unitDiagnostics` is the
   read-only accessor D3 allows.
5. Follow-up 026 lists what remains; `MEMORY.md` has 341 lines and `RULES.md`
   174.

Residual risk: the projection walks the graph's live units per Swift analysis
with a manifest above it; every Swift reader is woken by any manifest edit
above it; and `@testable import` closes no test-target scope until Probe Q is
run for `testable`.
