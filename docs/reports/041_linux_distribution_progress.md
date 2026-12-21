---
title: "Linux distribution progress"
doc_type: "progress_log"
lifecycle: "active"
status: "in_progress"
agent_action: "reference_for_context"
updated: "2026-12-21"
---

# 041: Linux Distribution Progress

Progress log for [Plan 041](../plans/041_linux_distribution.md).

## Preconditions And Plan Readiness Gate, 2026-12-21

| Item | State |
| --- | --- |
| Starting revision | `380e0bd` on `dev`, clean working tree |
| Published | `0.1.0` for macOS arm64 on GitHub, Homebrew, npm, and the MCP Registry |
| Toolchain | Zig 0.17.1, tree-sitter 0.26.3 (`cd4b6e2` in the upstream repository) |
| Overlapping plans | [Plan 033](../plans/033_test_suite_reliability.md) Stages 0 and 1 run as Stage 0 of this plan, with their own [log](033_test_suite_reliability_progress.md) |

The operator asked on 2026-12-21 to start with Stage 0, which includes pushing
to `dev`, and to postpone anything that needs their confirmation. Publication is
not authorized. No hard fail was found in the plan.

## Stage 0: Continuous Integration On Linux, 2026-12-21

Status: complete. The core, full, and `preview-gate` lanes pass on x86-64 and
arm64 from cold caches at `3df604b`, with the same counts as on macOS. The
[Plan 033 log](033_test_suite_reliability_progress.md#stage-1-add-ci-2026-12-21)
holds the results and two fixed findings: a test that only worked on macOS, and
downloads that broke during setup.

These jobs build with the default target of an Ubuntu host, which uses glibc. The
static musl binaries that the release will ship are Stage 1.

## Plan Change, 2026-12-21

The operator added update notices to `0.2.0`. They are the new Stage 2, and the
later stages moved by one. The last documentation commit of Stage 0, `1137f7e`,
also passed all six Linux jobs.

## Next

Stage 1: write ADR 033, pin and build the tree-sitter runtime in `build.zig`,
strip the release binaries, and compare Dubbo results across platforms.
`setup-linux-ci.sh` builds the runtime itself for now. Remove that part when
`build.zig` does it.
