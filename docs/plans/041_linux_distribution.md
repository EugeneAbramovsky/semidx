---
title: "Linux distribution"
doc_type: "plan"
lifecycle: "completed"
status: "completed"
agent_action: "historical_reference_only"
updated: "2026-12-22"
---

# 041 Linux Distribution

Ship prebuilt `semidx-mcp` for Linux on x86-64 and arm64 through the channels
[Plan 040](040_release_0_1_0.md) uses, so that a Linux user installs it with the
same commands as a Mac user. [Plan 042](042_windows_distribution.md) follows this
plan and reuses its runtime build, npm layout, and CI.

Record execution in the
[progress log](../reports/041_linux_distribution_progress.md).

## Why Now

The [backlog](../BACKLOG.md) made Linux conditional on platform availability
blocking early users. The operator chose on 2026-12-21 to do it without waiting
for that evidence: someone without a Mac cannot try semidx and is unlikely to
report it.

## Scope

- Targets `x86_64-linux-musl` and `aarch64-linux-musl`, static binaries with no
  library dependency.
- GitHub release archives, npm, Homebrew on Linux, and the existing MCP Registry
  entry. macOS arm64 keeps shipping from the same candidate.
- The tree-sitter runtime built from pinned source for every target.
- Test and preview lanes on both Linux architectures in GitHub Actions.
- Update notices: how to update, a reminder when a release build is old, and a
  message when the installed file is no longer the running one.
- Version `0.2.0`: a new platform is a feature.

Outside this plan: Windows, Intel Macs, distribution packages (`deb`, `rpm`, AUR,
Nix), a `curl | sh` installer, container images, code signing, checking for new
versions over the network, a server that restarts itself, and any change to graph
results.

## Evidence From A Trial Build, 2026-12-21

Run on a copy of `94ddb79` on the macOS host with Zig 0.17.1. Nothing was
committed.

| Check | Result |
| --- | --- |
| tree-sitter 0.26.3 runtime from its source with `zig cc` | builds for both targets from the single file `lib/src/lib.c` |
| `zig build install -Doptimize=ReleaseSafe -Dtarget=<target>` | exit 0 for both targets with **no source change**; statically linked ELF |
| Binary size, arm64 | 34 MB with debug information, 16.6 MB after `strip`, 2.7 MB compressed: the same as macOS |
| Test executables for `aarch64-linux-musl` | all 12 compile |
| Those test executables on Alpine 3.23.2, kernel 6.18.1, arm64 | 11 of 12 pass, `preview-gate` suites included. The repository-copy recovery case takes about 2.5 minutes. One case in `src/source/identity.zig` aborts with `BADF` |
| Cause of that abort | the test opens its temporary directory without `.iterate = true`, which Linux requires and macOS does not. With that one line changed in the copy the suite passes. The server opens its directories correctly |
| Apache Dubbo at `df9c5e1` on Alpine and on macOS | the same definition counts for the six names queried, and the same outcome, steps, and unresolved calls for all 14 `route` paths |
| Time from start to the first `semidx_sync` answer on Dubbo | 4.9 and 5.7 s on Alpine in a 4-CPU virtual machine, 5.7 s on the macOS host |
| Platform-specific code in `src/` | only the memory measurement in `src/call_path_measure.zig`, a developer tool, which reports `RssUnavailable` elsewhere |

What the trial did not cover: running the x86-64 build, a build made on Linux,
and any package.

## Decisions

- **Static musl binaries.** One file per architecture runs on any distribution,
  including Alpine. A glibc build would need a minimum version and a second build
  for musl systems. musl's allocator is known to be slow under load, but the
  trial shows no readiness cost on arm64. Stage 1 repeats the measurement on both
  architectures, with a stop rule.
- **The runtime comes from pinned source on every target.** Homebrew's
  `libtree-sitter.a` exists only for the host. `setup-tree-sitter-grammars.sh`
  checks out the runtime at a fixed commit, as it does for grammars, and
  `build.zig` compiles it. `-Dtree-sitter-prefix` keeps working when given
  explicitly. This changes
  [ADR 002](../adr/002_local_tree_sitter_parser_dependency.md), so Stage 1 records
  it as ADR 033. No build step uses the network, as before.
- **npm uses one main package and one package per platform.** `semidx` lists
  `semidx-darwin-arm64`, `semidx-linux-x64`, and `semidx-linux-arm64` as
  `optionalDependencies` pinned to its exact version; `os` and `cpu` make npm
  install only the matching one. This is the documented npm mechanism and the
  layout esbuild and Biome use. `npm install -g semidx` stays the only command.
- **The npm command becomes a small Node launcher.** A single `bin` entry can no
  longer point at one native file. Node resolves the platform package under npm,
  pnpm, and Yarn layouts, which a shell script cannot do reliably, and the same
  launcher serves Windows later. The cost is one Node process beside the server
  for npm users only; Homebrew and the archives run the native binary directly.
  ADR 033 records Node as a runtime of the npm package, not of the repository
  tooling.
- **Update notices need no network.** semidx promises no network connection by
  default, so it cannot know that a newer version exists. It says only what it
  knows: how old a release build is, and that its file was replaced. The second
  case is reported as a different installed version, not a newer one.
- **The age reminder starts at 90 days and can be changed.**
  `--update-reminder-days <n>` sets it and `0` turns it off. The first releases came
  two weeks apart, so there is no steady rhythm to derive a value from. Three
  months avoids a reminder between ordinary releases. Review the default when
  there is one.
- **The replaced file is found by the path the server was started with.** Homebrew
  switches a symlink, and Linux resolves `/proc/self/exe` to the old file, so the
  resolved path would miss the change. The server compares the identity of the
  file behind the original path. If that path cannot be determined, the state is
  `unknown` and there is no notice.
- **The server never restarts itself.** It would lose the graph and the entity ids
  an agent is using in the middle of its work.
- **Plan 033 owns CI.** Its
  [Stages 0 and 1](033_test_suite_reliability.md#stage-1-add-ci) already specify
  the Linux x86-64 workflow. This plan executes them and adds
  arm64 instead of describing a second workflow.

## Stages

### Stage 0: Continuous Integration On Linux

Execute Plan 033 Stages 0 and 1 and record them in that plan's log. Then add an
`ubuntu-24.04-arm` job that runs the same core, full, and preview lanes.

DoD: the core, full, and `preview-gate` lanes pass on x86-64 and arm64 from cold
caches, or each failure is a recorded finding with a reproducer.

Stop rule: a failure that shows different graph results on Linux stops the plan
until it is fixed. A test that only assumes macOS is fixed in the test.

### Stage 1: Runtime And Binaries

1. Write ADR 033 with the runtime, launcher, and target decisions, and link it
   from ADR 002.
2. Pin the runtime in the setup script, compile it in `build.zig`, and keep the
   header and the source from the same checkout.
3. Strip debug information from release binaries, and keep panics readable enough
   to report. Record the size with and without it.
4. Open the temporary directory of the `identity.zig` test with `.iterate = true`,
   and look for the same mistake in the other `testing.tmpDir(.{})` calls.
5. Index Apache Dubbo at `df9c5e1` on both Linux architectures and on macOS, and
   compare the definitions, call facts, and the 14 `route` call paths. They must
   be equal.
6. On each Linux architecture, compare the time to the first `semidx_sync` answer
   with the musl allocator and with Zig's `std.heap.smp_allocator`.

DoD: both targets build from `setup-tree-sitter-grammars.sh` and `zig build` alone
on macOS and on Linux; the macOS lanes still pass with the new runtime build; the
Dubbo results are equal.

Stop rule: if the musl allocator makes readiness more than 1.5 times slower than
`smp_allocator`, use the faster one for Linux and repeat the full lane before
continuing. The factor marks a difference a user would notice and measurement
noise would not explain.

### Stage 2: Update Notices

1. Add an "Updating" section to README and the MCP reference: how to see and
   install a new version through Homebrew and npm, GitHub release notifications,
   and that an open session keeps the old server until it is restarted.
2. Compile the commit time of the release into the binary. The packaging script
   passes it; a source build has none and gives no age notice.
3. Remember at startup which file the server was started from, and report in
   `semidx_health` and `semidx_sync` when a different file is there now.
4. Add both notices to `semidx_health` as structured fields with their state, the
   reason, and the command or action that helps. Add `--update-reminder-days` to
   `--help`, health, and the MCP reference, as
   [SPEC](../../SPEC.md#mcp-capability-discovery) requires.

DoD: tests cover a fresh build, an old build, a clock set before the build date,
the disabled reminder, a source build, a replaced file, a switched symlink, and a
removed file. On macOS and Linux, a real `brew upgrade` and `npm install -g` under
a running server make the notice appear, and the server keeps answering correctly.

### Stage 3: Packages

1. Extend `scripts/package-release.sh` to build all targets from one commit:
   three archives with checksums, three platform packages, the main package, the
   formula, and `server.json`. Replace the macOS-only checks per target: `file` and
   the ELF program headers must show a static executable of the right machine.
2. Write the launcher. It starts the platform binary with inherited stdio, passes
   arguments and the environment through, forwards `SIGINT`, `SIGTERM`, and
   `SIGHUP`, and exits with the child's status. When the platform package is
   missing it names the platform and the archive address and exits 1.
3. Give the formula `on_macos` and `on_linux` blocks with one URL and checksum per
   target.

DoD: every package holds the binary whose digest `BUILD_INFO.txt` records for its
target, and `npm pack` of the main package contains no binary.

### Stage 4: Qualify

Use clean Linux systems with no Zig and no compiler: Ubuntu 24.04 on x86-64 and
arm64 in GitHub Actions, and Alpine on arm64. On each, install from the archive
and from the npm tarballs; on Ubuntu also from the Homebrew formula. Run the
TypeScript and Zig session of Plan 040 against each install. Repeat the macOS
15.0 guest check, because the macOS packages change shape too.

DoD: the verification table below is filled in the progress log.

### Stage 5: Publish

Start only on the operator's explicit authorization, which names the
destinations. Follow Plan 040 Stage 4 with these differences:

- publish the three platform packages first and wait until the registry serves
  them, then publish `semidx`;
- each npm publication asks the operator for a browser confirmation, so expect
  four and one more for the `preview` tag;
- install from the public addresses on Ubuntu, Alpine, and macOS.

Stop rule: if a platform package cannot be published, do not publish `semidx`.
Its users would install a launcher without a binary.

### Stage 6: Align And Close

Update README, the MCP reference, the release notes, `MEMORY.md`, the roadmap, and
the backlog. In `CHANGELOG.md`, move the `Unreleased` section to `[0.2.0]` with the
publication date and point its compare links at the new tag. State in the capability matrix which platforms are verified.

## Verification

| Risk | Check |
| --- | --- |
| Linux reports a different graph | Full lane and `preview-gate` on both architectures; Dubbo counts and paths equal to macOS |
| The binary needs a library or a newer kernel | Static ELF; it starts on Alpine and Ubuntu 24.04 |
| x86-64 build uses instructions an older CPU lacks | Built for the baseline CPU; `BUILD_INFO.txt` records the target and CPU |
| The launcher breaks MCP stdio or leaves the server running | Session through the npm command; close stdin, send `SIGTERM`, and kill the launcher's parent, then check that no `semidx-mcp` process remains |
| npm installs without optional dependencies | `npm install --omit=optional` gives the launcher's message and exit 1 |
| pnpm or npx resolve the platform package differently | Run the installed command through npm global, `npx`, and `pnpm` |
| An upgrade from `0.1.0` breaks | Install `0.1.0`, upgrade to the candidate, compare version and digest |
| A notice is wrong or noisy | Stage 2 tests; no notice in a fresh release build or a source build |
| Checking the file slows or breaks answers | One file status call in `semidx_health` and `semidx_sync`; a failure gives `unknown`, never a tool error |
| The macOS build regresses | Host lanes, `minos 15.0`, only `libSystem`, and the guest check |

## Readiness

Checked against ADR 001, ADR 002, ADR 014, the capability discovery rules in
`SPEC.md`, Plans 033, 036, 037, and 040, `MEMORY.md`, and the backlog. ADR 002 changes in Stage 1. The backlog condition is
replaced by the decision above. No constitutional clause, semantic contract, or
language coverage changes. The names `semidx-darwin-arm64`, `semidx-linux-x64`, and
`semidx-linux-arm64` were free on npm on 2026-12-21.

Needs the operator: npm confirmations in Stage 5, and authorization to publish.
