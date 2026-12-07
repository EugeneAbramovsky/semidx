---
title: "Swift module and extension resolution"
doc_type: "follow_up"
lifecycle: "active"
status: "open"
agent_action: "use_as_input_for_future_plan_only"
updated: "2026-12-06"
---

# Swift Module And Extension Resolution

## Classification

`coverage_gap`

## Source

[ADR 018](../adr/018_add_minimal_swift_frontend.md) and the
[Plan 021 progress log](../reports/021_minimal_swift_frontend_progress.md).
Narrowed by [ADR 022](../adr/022_swift_member_calls_within_swiftpm_targets.md)
and [Plan 025](../plans/025_swift_member_calls_within_swiftpm_targets.md).

## Current Behavior

ADR 018 resolves a call inside a closed `private` or `fileprivate` `class` or
`struct` from one source unit. ADR 022 resolves a bare, `self.`, or `Self.`
call from a method of a top-level `class` or `struct`, or of an extension of
it, to the one method of that name across one conventional SwiftPM target,
with same-target extensions merged and with provider dependencies. These stay
unresolved, each with its own reason:
- calls in every `enum` and `actor`;
- calls in top-level functions, and global overload resolution;
- calls through receivers (`x.m()`, `Other.m()`);
- `init` and property calls;
- protocol members and protocol extensions, so every conforming type or
  extension;
- extensions of imported types, and calls across targets (`import Core`);
- custom manifests, version-specific manifests, Xcode projects, and the
  `Source`, `src`, `srcs`, and `Plugins` roots;
- calls in a target scope where any unit has a file-scope `#if` around a
  declaration, a file-scope macro, a file-scope attribute outside the built-in
  allowlist (`@testable import` and `@MainActor` included), an unrecorded
  `typealias`, or no confirmed absence;
- calls between `#if` and `#endif`, and calls inside closures and macro
  arguments.

Properties, `init`, and nested types are not definitions. The pinned grammar
does not parse a freestanding macro expansion in a type body. It parses
`a + m()` as a call of `a + m`, so such a call is unresolved with an empty
name.

## Deferral

Each remaining case needs evidence one target's source does not give:
implicit conformances supply `enum` and `actor` members from protocol
extensions; overload resolution among globals and receivers depends on the
call site's expected type; cross-target calls need the dependency graph of the
manifest; macro expansion and `#if` evaluation need build configuration.

## Acceptance Direction

Extend module scope only from explicit evidence, such as the target
dependencies a conventional manifest declares. Probe each new case with
`swiftc` before admitting it. Probe Q decides whether `testable` can join the
built-in attribute allowlist. Keep every case that depends on the call site's
expected type, a macro, or a compilation condition unresolved, with a reason
that names the missing evidence.

## Required Tests

Use compiler-verified multi-file positive and negative twins in one module and
across two targets. Cover:
- implicit `Equatable`, `Hashable`, and `Actor` conformances;
- global functions with label, return-type, and default-argument overloads;
- receiver calls on a declared type;
- cross-target calls through `import`;
- attached and freestanding macros and `#if` branches.

Also cover provider edits, removals, and renames, with incremental results
compared against a fresh index.
