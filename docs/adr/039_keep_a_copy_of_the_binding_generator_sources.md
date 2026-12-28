---
title: "Keep a copy of the binding generator sources"
doc_type: "adr"
lifecycle: "accepted"
status: "accepted"
agent_action: "reference_for_context"
updated: "2026-12-28"
---

# 039: Keep A Copy Of The Binding Generator Sources

## Feature Or Dependency

`translate-c` with its dependency `arocc`, the tool that turns the tree-sitter
header into Zig bindings during a build
([ADR 002](002_local_tree_sitter_parser_dependency.md)). It is a build tool: no
published binary holds it, and semidx never downloads it at run time.

## Context

Both projects live on codeberg.org. A setup without a cached tool fetched them
from there, with three attempts and no second address. This stopped the build
twice:

- 2026-12-21: two of four jobs failed before any test
  ([Plan 033 progress](../reports/033_test_suite_reliability_progress.md)); the
  three attempts were the answer.
- 2026-12-28: Codeberg answered 504 for at least an hour. Six of eight jobs of
  [run 52259689788](https://github.com/EugeneAbramovsky/semidx/actions/runs/52259689788)
  failed twice before any test, and the release of `0.3.0` waited.

A developer building semidx for the first time is stopped the same way.

## Decision

- The sources of `translate-c` at the pinned revision, with `arocc` in its
  `zig-pkg/` directory, are one archive in the release
  [`build-inputs-translate-c`](https://github.com/EugeneAbramovsky/semidx/releases/tag/build-inputs-translate-c)
  of this repository. The archive name carries the revision. Both licenses (MIT)
  stay in it.
- `scripts/setup-tree-sitter-grammars.sh` downloads that archive, accepts it only
  with the SHA-256 pinned in the script, and builds it with `--system`, which
  turns fetching off. An archive with another digest stops the setup.
- The release is marked as a prerelease, so it is never the latest version of
  semidx. A new revision adds an archive and keeps the old one: older commits
  still build.

## Rationale

Every other source of the build already comes from GitHub, where the checks run
too, so the copy adds no new host. Codeberg is needed only by whoever moves the
pinned revision.

Rejected:

- **Codeberg first, the copy as a fallback.** Two paths to test, and the fallback
  would run only on the day it is needed.
- **A GitHub Actions cache.** GitHub removes entries unused for a week, and a
  cache does not help a developer.
- **The archive inside this repository.** Every clone would carry about 600 KB per
  revision for good.
- **Committing the generated bindings.** They depend on the target and must match
  the linked runtime header, which ADR 002 checks by generating them.

## Evidence

- `git fsck` passed on the checkout the archive was made from, and `zig fetch`
  computed for the archived `arocc` the hash that the manifest of `translate-c`
  names.
- Built from the archive with an empty cache and the network denied, the tool
  produced byte-identical bindings to the previously installed one for macOS
  arm64, Linux x86-64, and Linux arm64.

## Adding A Revision

1. Export the revision of `translate-c` with `git archive` into `translate-c/`.
2. Put `arocc` into `translate-c/zig-pkg/<hash from build.zig.zon>/`; `zig fetch`
   on that directory must print the same hash.
3. Pack it as `translate-c-<revision>.tar.gz`, upload it to the release, and
   change `scripts/tree-sitter-translate-c.rev` and `TRANSLATE_C_SHA256` together.
