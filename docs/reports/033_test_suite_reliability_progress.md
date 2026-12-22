---
title: "Test suite reliability and incremental regression coverage progress"
doc_type: "progress_log"
lifecycle: "active"
status: "in_progress"
agent_action: "reference_for_context"
updated: "2026-12-21"
---

# 033: Test Suite Reliability Progress

Progress log for [Plan 033](../plans/033_test_suite_reliability.md).

## Preconditions And Plan Readiness Gate, 2026-12-21

Stages 0 and 1 start as Stage 0 of
[Plan 041](../plans/041_linux_distribution.md). Stages 2 to 4 are not started.
Plan 032, which this plan puts first, is completed. No hard fail was found.

Two choices differ from the plan text:

- The workflow also runs on pushes to `dev`. Work lands there directly, so a
  workflow limited to pull requests and `main` would report after the merge.
- It covers `ubuntu-24.04-arm` beside x86-64, as Plan 041 asks.

## Stage 0: Establish The Execution Baseline, 2026-12-21

Status: complete at `e6f86e9`, on a fresh clone with empty build caches. Host:
Apple M4, macOS 27.2.1, Zig 0.17.1, tree-sitter 0.26.3 from Homebrew, the pinned
grammars and binding generator.

| Command | Result |
| --- | --- |
| `zig fmt --check build.zig build.zig.zon src tests` | exit 0 |
| `zig build test-core -Dgrammars-dir=/nonexistent -Dtree-sitter-prefix=/nonexistent --summary all` | 6/6 steps, 119 of 120 passed, 1 skipped, 8 s |
| `zig build test --summary all` | 26/26 steps, 560 of 562 passed, 2 skipped, 43 s |
| `zig build preview-gate --summary all` | 20/20 steps, 48 `gate: hard pass`, no `gate: FAIL`, 123 s |
| `zig build test-core -Doptimize=fast --summary all` | 6/6 steps, 120 of 120 passed, 15 s |
| `zig build test` with both parser paths at `/nonexistent` | exit 1 and the setup message |

The two skips each run in another lane: the external-scale case in the optimized
core, and the repository-copy recovery case in `preview-gate`. The
[case inventory](033_test_suite_reliability_evidence/README.md) lists all 562
names and outcomes.

## Stage 1: Add CI, 2026-12-21

Status: complete. Run
[50833804312](https://github.com/EugeneAbramovsky/semidx/actions/runs/50833804312)
at `3df604b` passed from cold caches:

| Job | x86-64 | arm64 |
| --- | --- | --- |
| Core, formatting, and the missing-input check | 119 of 120, 1 skipped; 1 m 52 s | the same; 1 m 49 s |
| Full | 560 of 562, 2 skipped; 4 m 19 s | the same; 4 m 33 s |
| Preview gate | 48 hard passes, no failure; 7 m 48 s | the same; 5 m 51 s |

What was added and found:

- `.github/workflows/verification.yml` runs the core, full, and `preview-gate`
  lanes from cold caches with read-only permissions.
- `scripts/setup-linux-ci.sh` downloads Zig from a community mirror, accepts it
  only with the digest pinned in the script, builds the tree-sitter runtime from
  its pinned commit, and runs the existing grammar setup.
- Finding, fixed: the last test of `src/source/identity.zig` opened its temporary
  directory without iteration rights. macOS lists such a directory and Linux
  aborts with `BADF`. Reproduced on Alpine 3.23.2 arm64; the suite passes there
  with the fix. The server itself opens directories correctly.
- Finding, fixed: in the first run
  ([50831775848](https://github.com/EugeneAbramovsky/semidx/actions/runs/50831775848),
  `e6f86e9`) two of the four jobs that prepare parser inputs failed before any
  test, because Zig could not fetch a dependency of the binding generator from
  codeberg.org (`ProtocolError`). `setup-tree-sitter-grammars.sh` now fetches in a
  separate step and tries each download three times with a visible warning. No
  build or test is repeated. A cold setup gives the same grammar commits, and an
  unreachable repository still fails the script with exit 1.
