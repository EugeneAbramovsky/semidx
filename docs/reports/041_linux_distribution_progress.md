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

## Stage 1: Runtime And Binaries, 2026-12-21

Status: complete at `a9459a1`.

- [ADR 033](../adr/033_distribute_static_binaries_for_several_platforms.md) records
  the decisions. `build.zig` compiles the runtime from the checkout pinned in
  `setup-tree-sitter-grammars.sh` (`cd4b6e2`, 0.26.3). An explicit prefix still
  links an installed runtime; an incomplete one fails, and so does a missing
  checkout. The macOS full lane and `preview-gate` pass with the compiled runtime.
- Release builds for `x86_64-linux-musl`, `aarch64-linux-musl`, and
  `aarch64-macos.15.0` with `-Dstrip=true`: 17.0, 16.4, and 16.2 MB, 2.7, 2.6, and
  2.5 MB compressed. The macOS binary keeps `minos 15.0` and only `libSystem`.
- The complete Dubbo graph (`semidx-dev`: 4,050 files, 29,531 definitions,
  245,975 assertions) and every claim of every definition
  (`semidx-claim-sample --size 100000000`) are byte-identical on Alpine arm64 and
  macOS arm64: SHA-256 `9b659455…bc85c` and `e26e071f…b8283b`. Built and run on
  GitHub's Ubuntu 24.04 hosts, the static binaries for x86-64 and arm64 gave the
  same two digests
  ([run 50977815369](https://github.com/EugeneAbramovsky/semidx/actions/runs/50977815369)).
- Allocators on Alpine arm64, ten runs each to the first `semidx_sync` answer on
  Dubbo: 4.73 to 4.93 s with musl's allocator, 4.44 to 4.78 s with
  `smp_allocator`, about 5 % apart. On the GitHub hosts, 15 runs each: x86-64
  8.20 to 8.34 s with musl and 7.58 to 7.67 s with `smp_allocator`; arm64 10.51
  to 10.96 s and 9.67 to 10.17 s. Up to 8 % apart. Far from the stop factor of 1.5, so the musl
  allocator stays.
- A stripped binary printed only "stack tracing is disabled" on a crash. With
  `allow_stack_tracing` set in `src/mcp/main.zig` it prints addresses. A forced
  `SIGSEGV` showed them 4 to 12 bytes from those of an unstripped build of the same
  source, enough to find the function.
- Finding, fixed: the runtime includes Unicode data files under their own license,
  and the third-party notices of `0.1.0` and `0.1.0-preview.5` did not list it.
  `package-release.sh` now does, and fails without it.
- `setup-linux-ci.sh` no longer builds the runtime, and a new `static` job builds
  and tests the stripped musl binaries.

## Stage 2: Update Notices, 2026-12-21

Status: complete at `a9459a1`; all eight verification jobs passed there,
including the new static-binary jobs.

- `src/mcp/updates.zig` finds the file the server was started from by its start
  path, resolved against `PATH` for a bare name, and accepts it only if it is the
  running executable. `semidx_health` reports `updates.running_binary` and
  `updates.release`; `semidx_sync` adds `running_binary` when it is `replaced` or
  `missing`. `--update-reminder-days` (default 90, `0` off) is in `--help`, and the
  packaging script passes the commit time as `-Drelease-time`.
- Unit tests: source build, fresh and old builds, the threshold day, a clock
  before the release, a disabled reminder, UTC dates, a file replaced by rename, a
  switched symlink, a removed file, an unknown start, and locating by path and by
  `PATH`. A server test covers health and sync before and after a replacement,
  and the smoke test checks the real process started by its path.
- Real process: `semidx-mcp` started by name through a symlink on `PATH`, built
  with a release time 100 days back. Health showed `current` and the reminder.
  After the symlink was switched to another file, health and sync showed
  `replaced` with the restart action, and later answers were unchanged.
- Lanes on macOS: full and MCP pass; `preview-gate` 48 hard passes, no failure.
- Not done yet: a real `brew upgrade` and `npm install -g` under a running server,
  which need the new packages of Stage 3, and the same checks on Linux.

## Next

Stage 3: packages for all three targets, the npm launcher, and the formula with
Linux blocks. The temporary measurement workflow was removed after its run.
