---
title: "Tell where calls were not analyzed"
doc_type: "adr"
lifecycle: "accepted"
status: "accepted"
agent_action: "reference_for_context"
updated: "2026-12-27"
---

# 037: Tell Where Calls Were Not Analyzed

## Feature Or Dependency

Answers about callers. Every frontend covers part of its language and reports
what it skips as an `unsupported_construct` diagnostic of the unit, by construct
and count. An answer about one name did not show it. `semidx_references` for a
function called only from a skipped place returned no relationship and no
unresolved mention, which reads as "nobody calls this" (backlog item 25).

A probe with one file per language called one function from the places where a
language allows a call. Of 119 calls, 73 were in no part of the answer: in every
language, and in ordinary code. Java constructors, field initializers, and inner
classes, Kotlin and Swift initializers and getters, Python class attributes,
module-level statements in TypeScript, and Zig tests were among them.

## Decision

1. After a frontend has analyzed a unit, the parsed tree is walked once more by
   rules that know only what a call looks like in that grammar. A call, or an
   object creation, that no `CALLS` or `REFERENCES` claim of the unit was read
   from is recorded as an unanalyzed call: the unit, the last name of the callee,
   and the row of that name.
2. An unanalyzed call is not an assertion. It names no caller and no target, has
   no resolution, and takes no part in call paths, ranking, or relationship
   counts. It belongs to the latest analysis attempt of the unit, like a
   diagnostic, and is recorded also when that attempt failed because the source
   does not parse.
3. `semidx_references` and `semidx_impact` list them as `unanalyzed_calls` with a
   total, an own truncation flag, and a share of the response budget: for
   incoming, those with the target's name in the target's language; for
   outgoing, those inside the target. A `resolution` filter does not hide them,
   because they are not claims.
4. `semidx_call_path` that finds no path reports how many unanalyzed calls carry
   the target's name, when there are any, and proposes `inspect_callers`.

## Rationale

The alternative was to show the unit's diagnostics in the answer. Nearly every
unit has one, so it would say "something was skipped somewhere" to every
question and help with none.

Extending each frontend until it skips nothing is the real cure for a missing
fact, and remains the way to add coverage. It cannot be the answer to silence:
it would need eight frontends to be complete, and every later gap would be
silent again. The walk does not depend on a frontend reporting what it left out,
so a gap nobody knows about shows itself.

Recording these calls as unresolved `CALLS` claims was rejected. Such a claim
needs a source entity, and for a call in a constructor or a test block there is
none; naming the file as the caller would say more than is known.

## Limits

The rules cover calls and object creation. A function passed as a value, a
Java method reference (`this::run`), an annotation, a call in a string or a
template, and a call through a macro are not listed. Text search stays the way
to be sure before something is removed.

## Evidence

- The probe became a test with one source per language: every call is either a
  claim or an unanalyzed call, on exactly the marked lines.
- 400 names each in Apache Dubbo (Java), this repository (Zig), and AISymphony
  (Elixir and TypeScript) were compared with a text search for `name(`, comments
  and definitions left out: 7,474 lines. The lines the search found and the
  answer did not were comments, SQL, annotations, declarations, and one fixture
  that is broken on purpose.
- Cost in a release build, one start each before and after: Dubbo 331 MB both
  times, 5.2 s and 5.1 s; Hadoop with 12,900 files 1,508 and 1,515 MB, 45.6 s and
  47.7 s. A changed sync of Dubbo has a median of 157 ms before and 154 ms after.

## Constitutional Decision Test

1. The graph stays the source of truth: the record comes from the same parsed
   source and says only that a call was seen there.
2. Nodes are unchanged, and no entity or relationship kind is added.
3. Facts, unresolved, and approximate claims stay distinct from each other and
   from what was not analyzed, which is now visible per question.
4. Identity and edit correspondence are unchanged.
5. Language meaning stays in the frontends: the walk reads grammar, not meaning.
6. Operation stays local, and no dependency is added.
