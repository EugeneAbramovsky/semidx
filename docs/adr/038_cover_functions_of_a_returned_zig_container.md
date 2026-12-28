---
title: "Cover functions of a returned Zig container"
doc_type: "adr"
lifecycle: "accepted"
status: "accepted"
agent_action: "reference_for_context"
updated: "2026-12-27"
---

# 038: Cover Functions Of A Returned Zig Container

## Feature Or Dependency

Zig frontend coverage
([ADR 006](006_allow_narrow_zig_member_definitions_and_local_import_calls.md),
[ADR 031](031_resolve_zig_container_qualified_and_typed_receiver_calls.md)). A
generic type in Zig is a function that returns a container:
`fn List(comptime T: type) type { return struct { ... }; }`. Its functions were
neither definitions nor analyzed, so `isValidNormalizedRelativePath` in this
repository missed its caller `Args(tool).locator`.

## Decision

1. When a statement of a top-level function's own body is
   `return <container expression>;`, each named `fn` declared directly in that
   container is a definition: role `function`, `container_path` naming the
   function, label `zig.placement = returned_container_member`, and a `DEFINES`
   fact from the function.
2. Calls in those functions follow the existing rules, with one addition: the
   parameters and bindings of the enclosing function count as local names, so a
   bare name one of them has stays unresolved.
3. These functions are not call targets. `List(u8).init()` and `list.init()`
   stay unresolved, because the rules do not evaluate the call that makes the
   type.
4. A container returned from a nested block or an `if` is not covered, because
   the function then returns one of several. Its calls are listed as unanalyzed
   ([ADR 037](037_tell_where_calls_were_not_analyzed.md)).

## Constitutional Decision Test

1. The graph stays the source of truth.
2. Nodes gain definitions of an existing role; no kind is added.
3. Facts and unresolved claims stay distinct; no name match becomes a fact.
4. The new definitions use the existing identity rule: name, role, and container
   path in the unit. Renaming the enclosing function is identity loss for them.
5. Zig meaning stays in the Zig frontend and its labels.
6. Operation stays local, and no dependency is added.
