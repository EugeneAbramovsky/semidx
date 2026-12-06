---
title: "Swift member calls within SwiftPM targets progress"
doc_type: "progress_log"
lifecycle: "active"
status: "in_progress"
agent_action: "reference_for_context"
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

### Next

Stage 2: the target-scope projection in `src/frontends/swift_modules.zig`,
the Swift analysis context, and the call rule of ADR 022 section 4. Two
decisions are planned for it, both toward fewer facts: a directory whose
manifest has a version-specific sibling `Package@swift-*.swift` has no
target scope, because SwiftPM may read that manifest instead; and a method of
an extension with a `where` clause counts as a competitor but is never a
target, because its availability depends on a constraint the rule does not
evaluate.
