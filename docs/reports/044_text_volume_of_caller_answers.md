---
title: "Text volume of caller answers"
doc_type: "review"
lifecycle: "completed"
status: "final"
agent_action: "historical_reference_only"
updated: "2026-12-27"
---

# 044 Text Volume Of Caller Answers

Question: when an agent asks who calls a method, how much text does it get from a
text search and from semidx? This counts characters. It does not measure whether
the agent then answers better or faster.

## Method

- Corpus: Apache Dubbo at `df9c5e1`, 4,050 Java files.
- Server: a macOS arm64 `ReleaseSafe` build of `e1a6b19`, as releases are built.
- Methods: the 15,527 pairs of a file and a method name in the main source trees,
  grouped by the number of files that define the name. From each group the first
  100 in the order of a hash of path and name.
- Text search: `rg -n --no-heading -F 'name(' -g '*.java' .`, which includes the
  definitions, comments, and tests.
- semidx: `semidx_references` with the name and the path of the file, as text of
  the tool result. Tests are left out and counted, as by default.

## Result

Medians, in characters:

| Files that define the name | Methods | Text search | semidx, nothing cut | semidx, default limits | semidx shorter |
| --- | ---: | ---: | ---: | ---: | ---: |
| 1 | 4,366 (28%) | 386 | 1,436 | 1,433 | 5 of 100 |
| 2 to 5 | 4,806 (31%) | 1,362 | 1,759 | 1,756 | 28 of 100 |
| 6 to 20 | 3,668 (24%) | 8,646 | 4,177 | 4,174 | 91 of 100 |
| more than 20 | 2,687 (17%) | 56,058 | 21,860 | 11,927 | 100 of 100 |

With default limits 70 of the 100 answers in the last group were cut and said so.

## Reading

- For a name that few files define, text search is shorter. An answer of semidx
  has a fixed part of about 1,200 characters.
- For a name that many files define, semidx is two to three times shorter with
  nothing cut, and the difference grows with the number of definitions.
- The two texts are not equal. A line of the text search carries source, and an
  agent may be able to judge it at once. A line of semidx carries a place and what
  is known about the call there, and the agent reads the lines it needs.
