---
title: "Linux distribution progress"
doc_type: "progress_log"
lifecycle: "completed"
status: "completed"
agent_action: "historical_reference_only"
updated: "2026-12-22"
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

## Stage 3: Packages, 2026-12-21

Status: complete in `bcd9a40`.

- `scripts/package-release.sh` builds `macos-arm64`, `linux-x64`, and `linux-arm64`
  from one commit: an archive with its checksum and an npm platform package
  (`semidx-darwin-arm64`, `semidx-linux-x64`, `semidx-linux-arm64`) for each, the
  main package `semidx`, a formula with `on_macos` and `on_linux` blocks, and
  `server.json`. A Linux binary must be a static, stripped ELF of its machine; the
  macOS checks are unchanged. `BUILD_INFO.txt` names every digest.
- The main package holds only `bin/semidx-mcp.js`, the launcher from
  `packaging/npm/`, and pins the three platform packages as optional
  dependencies of the same version. The script fails if it holds a native
  binary or another launcher.
- A build at `bcd9a40` (186 s) passed all checks. On the macOS host, the main
  and the darwin package installed from their tarballs. Through the launcher,
  `semidx_health` reported the platform package's binary as the running one, and
  `semidx_find_definitions` answered. Closing stdin ended both processes with
  status 0; `SIGTERM` to the launcher ended the server, and the launcher with the
  same signal (143); after `SIGKILL` of the launcher no server remained. An
  unknown option gave exit 2 through the launcher, as it does directly. With
  `--omit=optional` the command names the missing package and exits 1.
- Not checked here: the Linux packages, the formula with Homebrew, `npx` and
  `pnpm`, and an upgrade from `0.1.0`. They belong to Stage 4.

## Plan Change, 2026-12-21

The operator decided that Stage 4 runs on local virtual machines instead of
GitHub Actions, and that no draft release is made. A real x86-64 processor is
checked in Stage 5 on the published GitHub archives, before npm. The CI lanes
already build and test the static binaries on both architectures for every push.

## Stage 4: Qualify, 2026-12-21

Status: complete for candidate `db52ab8`.

### Candidate

`955ee8b` sets the product version to `0.2.0` in `build.zig.zon`, the smoke test,
the MCP reference, and the capability matrix. At the operator's request `904feea`
adds the eight built-in languages to the npm keywords, which `0.1.0` lacked, so
the first candidate, built from `955ee8b`, is superseded
(`dist/0.2.0-superseded-955ee8b`). The repository's GitHub topics gained the same
seven language names on the same day. The candidate from `904feea` was qualified
in full and then superseded by `db52ab8`, which fixes the CPU finding below
(`dist/0.2.0-superseded-904feea`).

Built by `./scripts/package-release.sh` from `db52ab8`; all its checks passed.
`BUILD_INFO.txt` records `CPU baseline` for every target. Release time
`1797923446` (2026-12-22T07:10:46Z). The main npm package is byte-identical to
the one from `904feea`, since it holds no binary.

| File | SHA-256 |
| --- | --- |
| `bin/semidx-mcp`, macos-arm64 | `78b1d9886c33f321bcae0a085865c0ea01f85fe6e25f2d685f93fcf8fb67a634` |
| `bin/semidx-mcp`, linux-x64 | `3fc5051ea9722482f95128fdd55a22dc1b9a8d8ddf65ed08a5479f04b48ff757` |
| `bin/semidx-mcp`, linux-arm64 | `41a3e7d9043e8189dd53e5ec914d92aa68c25e4af0bd4538cbc4e370993ecbf7` |
| `semidx-0.2.0-macos-arm64.tar.gz` | `8a5e6a01f467fca9bf931dbf2bff17221e18ee2dcd284a18b3479621c80131ec` |
| `semidx-0.2.0-linux-x64.tar.gz` | `bb6a5957154496f197fe78bd01cf9677a2415c58b018b81856d54f73fb50652d` |
| `semidx-0.2.0-linux-arm64.tar.gz` | `46186a025d74440c8b6684dd2899653b17d728a1fec2eea2a01513623503450c` |
| `semidx-darwin-arm64-0.2.0.tgz` | `a13af646cad6e5449a966988bac51dc28314b2520e27b5c378507aca206bf16f` |
| `semidx-linux-x64-0.2.0.tgz` | `c2b3f28102e9eb63376d54c7245728a77bb50bb0b4f7d6b84806f2df7be98dbe` |
| `semidx-linux-arm64-0.2.0.tgz` | `bc86dbd8c2aa805d4b4c55d9c2a290db463d41d739eb92f60de8537dfb6f44e5` |
| `semidx-0.2.0.tgz` | `4b587dd3a9ac7eae034ba07f993832cea5b4d95da6e458ec2d61ef1c4d90ef90` |

### Host Gates

At `904feea` on the macOS host; `db52ab8` changes only the packaging script: `check-zig-version.sh` and `zig fmt --check build.zig
src tests` exit 0; `zig build test-core -Dgrammars-dir=/nonexistent` 6/6 steps;
`zig build test test-mcp preview-gate` 43/43 steps, 48 `gate: hard pass`, no
`gate: FAIL`. All eight CI jobs passed at `03fef89`, whose source and build files
equal `db52ab8`'s
([run 50996451747](https://github.com/EugeneAbramovsky/semidx/actions/runs/50996451747)).

### Method

- **Systems.** Lima 2.0.3 with Apple Virtualization: Alpine 3.23 (kernel 6.18.1,
  arm64) and Ubuntu 24.04.3 (kernel 6.8.0, arm64), neither with Zig, a C
  compiler, or tree-sitter. The x86-64 checks ran in the Ubuntu guest under
  Rosetta, with the official Node 22.12.0 `linux-x64` build (checked against
  `SHASUMS256.txt`) and `libc6:amd64`; Node then reports `linux/x64`, so npm and
  the launcher choose the x86-64 package. This is translation, not an x86-64
  processor. The `tart` guest is the macOS 15.0 (`24A335`) one of Plan 040, with
  `semidx 0.1.0` still installed from the tap. Each guest saw only the folder of
  candidate files, read-only.
- **npm before publication.** A small local registry served the packuments and
  tarballs of the candidate and of the published `semidx-0.1.0.tgz` (the same
  bytes as on npm, `b3da45b4…f231`) and answered 404 for every other name. npm,
  `npx`, and pnpm therefore resolved the optional platform packages and laid out
  `node_modules` as they will from the public registry. No guest asked it for
  any other package.
- **Session.** The TypeScript and Zig session of Plan 040 Stage 3, run by Node:
  both paths, `no_path` after the chains are broken and synced, the same paths
  after restoring, and only protocol messages on stdout.
- **Process.** Closing stdin; `SIGTERM` to the command; `SIGKILL` of the command
  and then closing the client's end of stdin; an unknown option.
- **Notices.** A server started by the installed command, with a real package
  manager run under it, then `semidx_health`, `semidx_sync`, and one more query.

### Results

Every check below ran on the candidate from `904feea` and again on the one from
`db52ab8`, with the same results.

| Check | macOS 15.0 guest | Alpine arm64 | Ubuntu arm64 | Ubuntu x86-64 (Rosetta) | macOS host |
| --- | --- | --- | --- | --- | --- |
| Archive: checksum, version, digest | pass | pass | pass | pass | pass; signature valid |
| Session from the archive | pass | pass | pass | pass | pass |
| Process checks, binary | 0, no process left, 2 | same | same | same | same |
| `npm install -g semidx` | Node 26.15.1, npm 11.21.3: pass | Node 24.24.0, npm 11.11.0: pass | Node 18.19.1, npm 9.2.0 (apt): pass | Node 22.12.0, npm 10.9.0: pass | Node 25.6.1, npm 11.11.0: pass |
| Platform package and digest under `semidx/node_modules` | darwin-arm64 | linux-arm64 | linux-arm64 | linux-x64 | darwin-arm64 |
| Session and process checks through the launcher | pass | pass | pass | pass | pass |
| `npx semidx@0.2.0` | pass | pass | pass | pass | pass |
| `--omit=optional` | names the package, exit 1 | same | same | same | same |
| pnpm global and `dlx` | | | | pnpm 10.0.0: global pass | pnpm 11.15.1: global and `dlx` pass |
| Homebrew | 7.0.21: `brew upgrade` from 0.1.0, `brew test`, session | | 7.0.22: install from the release formula with local URLs, `brew test`, session | | |
| Upgrade from `0.1.0` | Homebrew and npm: version and digest of the candidate; the running 0.1.0 server kept answering | | | | npm: same |
| Notice under a real reinstall | `brew reinstall` and `npm install -g --force`: `replaced` in health and sync, answers unchanged | `npm install -g --force`: same | `npm install -g --force` and `brew reinstall`: same | `npm install -g --force`: same | `npm install -g --force`: `replaced`; downgrade to 0.1.0: `missing` |
| npm refuses another platform | | | | | `EBADPLATFORM` |
| Quarantined archive binary | does not run: killed (137) for `904feea`; for `db52ab8` it waited, probably on a Gatekeeper dialog in the guest, until stopped | | | | |

A fresh release build reported `current` and no reminder everywhere.

The plan's x86-64 CPU risk: rebuilding `linux-x64` and `linux-arm64` from
`904feea` with an explicit `-Dcpu=baseline` gave that candidate's digests byte for
byte, and a macOS build with and without it in one directory gave equal digests.
Zig's default for a named target is therefore the baseline CPU, and passing it
changes no instruction. The macOS binary keeps its debug map, which names the build
directory, so only builds in the same directory are byte-identical; the stripped
Linux binaries do not depend on it.

### Findings

- **P3, fixed in `db52ab8`.** `BUILD_INFO.txt` named the target but not the CPU,
  which the verification table requires, and `package-release.sh` relied on Zig's
  default instead of passing `-Dcpu=baseline`. The operator chose to fix it
  before the release.
- **P3, open, documentation.** pnpm keeps each version of a global package under
  its own path (`.pnpm/semidx-linux-x64@0.2.0/...`), so after `pnpm update` the
  file a running server started from is still there and no notice appears. npm
  and Homebrew replace the file and the notice works. Stage 6 says this in the
  "Updating" section.
- Note: Homebrew 7.0.21 on macOS 15.0 prints its Tier 2 support notice; the
  install is unaffected. pnpm 11 needs Node 22.13 or later, which concerns pnpm,
  not semidx.
- The checks were scripted outside the repository. Errors in those scripts were
  fixed and the affected checks repeated: a process count that matched nothing,
  a shared npm cache that a `sudo` install made unwritable, a guest left without
  the `0.1.0` formula for the upgrade check, and pnpm metadata cached from the
  superseded candidate under the same version number, which the public registry
  cannot produce.

## Changelog, 2026-12-21

At the operator's request the repository gained `CHANGELOG.md` in the Keep a
Changelog 1.1.0 format: `0.2.0` under `Unreleased`, and every earlier version
distilled from its release notes. It owns the change list; the
[release notes](../releases/v0.2.0.md) keep install, platforms, upgrade notes,
and checksums and link to it, as the documentation policy now states. Stage 6
dates the `0.2.0` section.

## Stage 5: Publish, 2026-12-21 And 2026-12-22

Status: complete. The operator authorized all four channels.

`dev` was merged into `main` as `90eea2c`, whose tree equals `dev` at `f60b000`.
The annotated tag `v0.2.0` points at `db52ab8`, the commit the packages were
built from.

| Channel | Publication | Public check |
| --- | --- | --- |
| GitHub | [`v0.2.0`](https://github.com/EugeneAbramovsky/semidx/releases/tag/v0.2.0), latest, not a prerelease, published 2026-12-22T07:46:16Z, with three archives and their checksums | Each archive downloaded without authentication equals the candidate byte for byte |
| Homebrew | `homebrew-tap` commit `7a5980f` | Linux x86-64 and arm64 on GitHub's hosts and Ubuntu arm64 in Lima: `brew install`, `brew test`, session. macOS 15.0 guest: `brew upgrade` from the published `0.1.0` under a running `0.1.0` server, which kept answering |
| npm | `semidx-darwin-arm64`, `semidx-linux-x64`, `semidx-linux-arm64`, then `semidx`, all `0.2.0` by `eugene.abramovsky`; `latest` and `preview` name `0.2.0` | Each registry `dist.shasum` equals its candidate tarball. `npm install -g semidx` and `npx semidx@0.2.0` on the macOS guest, Alpine arm64, Ubuntu arm64 (Node 18), and Ubuntu x86-64 (Rosetta) |
| MCP Registry | `io.github.EugeneAbramovsky/semidx` `0.2.0`, published 2026-12-22T08:09:05Z | The public API returns it as active and latest, with the npm package `semidx` `0.2.0`; `0.1.0` stays listed |

Every public install has the candidate digest of its platform and passed the
TypeScript and Zig session.

**Real x86-64.** A temporary workflow (`a853b1c`, removed in `8ead41c`) ran on
GitHub's hosts: an AMD EPYC 7763 for x86-64 and a Neoverse-N2 for arm64. It
downloaded the published archives, checked them against their `.sha256`, ran the
session, and installed from the public tap. Both binaries had the candidate
digests ([run 51003946241](https://github.com/EugeneAbramovsky/semidx/actions/runs/51003946241)).

Notes:

- npm publications now pass through a processing step. Each new version
  appeared one to four minutes after `npm publish` returned.
- Each of the four packages lists a version `0.0.0-stage`, described as
  "Temporary package placeholder for staged publishing": two files, 328 bytes,
  no command. npm created it when each package was created: `semidx` has had one
  since its first publication on 2026-12-07, the platform packages since
  2026-12-22. npm's [staged publishing](https://docs.npmjs.com/staged-publishing/)
  page names the placeholder only for `npm stage publish` of a new package and
  says nothing on removing it. It moves no dist-tag and matches no range a user
  would install, so it was left alone.
- The npm login and the registry token had expired. `npm login --auth-type=web`
  failed inside a pseudo-terminal without a browser and succeeded in a visible
  Terminal window. The three platform packages and the `preview` tag each asked
  for a browser confirmation; `semidx` was accepted without one, within minutes
  of the others.
- The macOS guest prints Homebrew's Tier 2 notice for macOS 15.0, as in Stage 4.

## Stage 6: Align And Close, 2026-12-22

Status: complete; the plan is completed.

- README: the quick start names Linux, npm names its Node.js requirement, only
  Intel Macs and Windows are sent to the source build, and "Updating" says to
  restart the agent after `pnpm update`.
- The [MCP reference](../mcp/local_preview.md): installs for `0.2.0` on three
  platforms, the npm launcher and its message without the platform package, and
  the pnpm note in "Updates".
- The [release notes](../releases/v0.2.0.md) are active, dated 2026-12-21, and
  name the real x86-64 and arm64 hosts of Stage 5. `CHANGELOG.md` moved `0.2.0`
  out of `Unreleased` with its compare link.
- The [capability matrix](../spec/capability_matrix.md) states the platforms and
  the Dubbo equality; `MEMORY.md`, the roadmap, and the backlog name `0.2.0` as
  the current release and Windows as next.

Drift control: ADR 033 is accepted and matches what shipped; ADR 002 already
points at it; `SPEC.md`, `CORE.md`, and `CONFORMANCE.md` are unaffected, since
graph results did not change. No follow-up remains open from this plan. Left for
the operator: the Lima guests, the macOS guest (24 GB), and the macOS 15 restore
image, which are proposed for removal.
