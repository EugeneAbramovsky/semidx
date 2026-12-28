---
title: "Answer references in lines and count tests apart"
doc_type: "adr"
lifecycle: "accepted"
status: "accepted"
agent_action: "reference_for_context"
updated: "2026-12-27"
---

# 035: Answer References In Lines And Count Tests Apart

## Feature Or Dependency

`semidx_references` of the MCP preview
([ADR 005](005_add_zig_frontend_and_local_mcp_preview.md)). An agent keeps every
answer in its context window, and in one measured session agents went around
semidx with text search because its answers cost more than the search did
(backlog tasks 8 and 9). The question "who calls `ask`" by name alone was
answered with 32,474 characters: relationships of every definition of that name,
each with its ids, producer, resolution, freshness, and nested evidence, and 61
percent of it came from tests.

## Decision

1. `detail` of `semidx_references` gains `lines` and defaults to it. A place is
   one string, `path:line caller` or `path:line -> callee callee-path:line`.
   `compact` and `full` stay as they were, on request.
2. An unmarked line is a current `CALLS` fact of the producer that `line_format`
   of the same answer names. Whatever differs is marked in brackets: another
   kind, an unresolved or approximate claim, a stale one, another producer.
   Unresolved mentions stay a list of their own, and each carries its reason:
   in words where the reason first occurs, by its number afterwards.
3. In `lines`, a name that several source units define is answered with its
   candidates and without a relationship list. The list is absent, not empty, so
   it cannot read as confirmed absence. Several definitions in one unit, such as
   overloads, are answered together, and each line names the one it concerns.
4. `tests` (`count`, `include`, `only`; default `count`) leaves claims made from
   test code out of the lists at every `detail` and reports how many. Claims
   about a definition that is itself test code are always listed.
5. Test code is told by the frontend's role `test`, by directory and file name,
   and by the root-relative places given with `--test-path`
   (`src/mcp/test_code.zig`). Full `semidx_health` shows the rule and how many
   units each configured place holds.

## Rationale

The short form drops repetition, not claims: what every line would repeat is
stated once. Marking only the exceptions keeps them visible, where a category on
every line makes them look alike.

Tests are counted rather than hidden, because before a change it matters which
of them check the code. The rule by path is a convention of this consumer. The
graph does not record it, so it decides only where a claim is listed.

`semidx_find_definitions` keeps its form: the frozen measurement driver of
[Plan 017](../plans/017_adoption_baseline_and_priority_selection.md) reads ids
from its default answer, and that server refuses unknown arguments. Its compact
form is backlog task 7.

## Constitutional Decision Test

1. The graph stays the source of truth: every line renders one recorded claim.
2. Nodes are unchanged.
3. Facts, unresolved, and approximate claims stay distinct, and every line is
   attributable to a producer, by its mark or by `line_format`.
4. Identity is unchanged; definitions carry their entity id.
5. One answer reads one snapshot, as before.
6. The rule for tests covers all languages and changes no language meaning.
7. The rule for tests lives in the consumer and never enters the model.
8. Nothing is transmitted.

## Consequences

- A client that reads objects from the default answer has to pass
  `detail: "compact"`, and `tests: "include"` to see claims from tests.
- Entity ids of callers and assertion ids are only in `compact` and `full`.
- A test block inside a source file counts as code unless the frontend gives it
  the role `test`.
- An answer with one or two short relationships can be longer than before: its
  constant part, about 850 characters, now outweighs them.

## Verification Evidence

Measured on 2026-12-27 on the AISymphony working copy (476 units), characters of
the text answer, `0.2.0` against this change:

| Question | `0.2.0` | Now |
| --- | --- | --- |
| `ask`, name alone | 32,474, cut by the budget | 6,735, candidates |
| `ask` with its path | 3,236 | 1,103 |
| `judge` with its path | 1,450 | 925 |
| `edit` with its path | 1,503 | 977 |
| `call` with its path, no callers | 630 | 864 |

`src/mcp/root.zig` tests the line form, the marks, the candidates, the three
values of `tests`, and `--test-path`; `src/mcp/test_code.zig` tests the rule.
