---
title: "Release 0.1.0 progress"
doc_type: "progress_log"
lifecycle: "completed"
status: "completed"
agent_action: "historical_reference_only"
updated: "2026-12-21"
---

# 040: Release 0.1.0 Progress

Progress log for [Plan 040](../plans/040_release_0_1_0.md).

## Preconditions And Plan Readiness Gate, 2026-12-20

| Item | State |
| --- | --- |
| Starting revision | `0cfa879` on `dev`, clean working tree, 29 commits ahead of `origin/dev` |
| Published | `0.1.0-preview.5` on GitHub (prerelease), Homebrew, and npm, where `latest` and `preview` both name it. The MCP Registry returns no `semidx` entry |
| Toolchain | Zig 0.17.1 (`.zigversion`), tree-sitter runtime from `/opt/homebrew/opt/tree-sitter` |
| Overlapping plans | 015, 017, 033, 035, and 036 are unfinished, and none changes what this release ships |

Operator instruction, 2026-12-20: write the plan and prepare the release
locally. No push, tag, merge, or publication is authorized, so work stops before
Stage 4. No hard fail remains. The open decision on the macOS 15 guest has a
stop and resume rule in Stage 3.

## Stage 1: Close What The Release Ships, 2026-12-20

Status: complete.

- Plan 039 was reviewed after closure. Its fixes are `d1e5c02` to `bc1f2e7`
  ([review](039_minimal_typescript_frontend_progress.md#standalone-review-after-closure-2026-12-20)).
- Plan 038 shipped code in `dev` while its review was still blocked, and the
  capability matrix described none of its rules. The fixes were reviewed and
  accepted, and the plan was closed with its documents aligned in `e3606d6`
  ([review](038_zig_container_and_typed_receiver_calls_progress.md#follow-up-review-and-closure-2026-12-20)).
  Its finding F1 stays open. The MCP scan omits files large enough to trigger it.

## Stage 2: Prepare The Candidate, 2026-12-20

Status: complete for the candidate below. Any later source change needs a new
one.

`a9ca140` sets the product version to `0.1.0` in `build.zig.zon`, the smoke test,
the MCP reference, and the capability matrix, and makes the npm package publish
under `latest`. The first candidate was built from it. `829eae1` fixes the output
finding below, and `d618152` carries the public texts and is the current
candidate. The earlier builds are kept in `dist/0.1.0-superseded-<commit>/`. The [release notes](../releases/v0.1.0.md) are
a draft until publication. The install section of the MCP reference still
names preview.5, because it is what those addresses serve today.

Built by `./scripts/package-release.sh --commit d618152` into `dist/0.1.0/`,
which git ignores:

| Item | Value |
| --- | --- |
| Commit | `d61815226d47639b14177924b57ed5f0f3d91b8f` |
| Target | `aarch64-macos.15.0`, ReleaseSafe, binary `minos 15.0` |
| Toolchain | Zig 0.17.1; tree-sitter 0.26.3, `minos 15.0` |
| New grammar pin | typescript `f975a62` (`typescript` and `tsx`); the other seven are those of preview.5 |
| Linked libraries | `/usr/lib/libSystem.B.dylib` |
| `bin/semidx-mcp` SHA-256 | `79881fa86e8cab695f7b508d544293df9c5ac8a545aa1dffd50dcfe58cc0bf06` |
| `semidx-0.1.0-macos-arm64.tar.gz` SHA-256 | `7babec67728c719b24ac8fddd0fc3e453601ca96d3e8f4651439c41efd6363d3` |
| `semidx-0.1.0.tgz` SHA-256 | `b3da45b4e60033c4408784bc2368076ed1249aacf7cb1a8074f6069bbb60f231` |

## Stage 3: Qualify The Candidate, 2026-12-20

Status: complete for candidate `d618152`, on the host and on the advertised
minimum macOS.

### Host Gates

On a fresh clone at `829eae1`, starting with empty build caches. `d618152`
changes no file under `src`, `tests`, or `fixtures` and no build file, so the
gates were not repeated for it. The package checks below were.

| Command | Result |
| --- | --- |
| `./scripts/check-zig-version.sh`, `zig fmt --check build.zig src tests` | exit 0 |
| `zig build test-core -Dgrammars-dir=/nonexistent` | 6/6 steps, 119 of 120 tests passed, 1 skipped |
| `zig build test test-mcp` | 27/27 steps, 560 of 562 tests passed, 2 skipped |
| `zig build preview-gate`, with nothing else running | 20/20 steps, 48 `gate: hard pass`, no `gate: FAIL` |
| `zig build test-core -Doptimize=fast` | 6/6 steps, 120 of 120 tests passed |

The skips are two different tests, and each ran in another lane. "The work bound
holds past the scale that motivated it" needs 12,500 units, which a debug build
skips, and passed with `-Doptimize=fast`. The repository-copy refresh recovery
test is skipped in the ordinary MCP lane and passed in `preview-gate`.

### Packages

| Check | Result |
| --- | --- |
| Archive | checksum OK; `semidx-mcp 0.1.0`; candidate digest; valid signature; notices for Zig, tree-sitter, and eight grammars |
| npm 11.11.0, Node 25.6.1 | offline install into a new prefix: `semidx-mcp 0.1.0`, candidate digest |
| npm on another platform | `process.platform` and `process.arch` overridden to `linux`/`x64`: `EBADPLATFORM` |
| `npx` with the tarball | runs `semidx-mcp` although the package is named `semidx`, so no second `bin` entry is needed |
| Registry identity | `mcpName` and `server.json` `name` are both `io.github.EugeneAbramovsky/semidx`; all three versions are `0.1.0` |
| `server.json` | differs from the preview.5 manifest, which the publisher tool accepted as valid, only in `name` and the versions; the name matches the pattern of the 2025-12-11 schema. A full schema validation was not run: no validator is installed, and `mcp-publisher validate` belongs to Stage 4 |
| Homebrew formula | Ruby syntax OK; differs from the published formula only in `url`, `version`, and `sha256`. Installed in the guest below, not on the host |

### Stdio And Call Paths

The binary from the archive and the one from npm each served a session on a small
root: exit 0, 21 stdout lines, all protocol messages. All eight parsers were
available.

| State | TypeScript, `begin` to `arrive` | Zig, `beginZ` to `Server.respond` |
| --- | --- | --- |
| Original | `start.ts:3`, `lib/middle.ts:3` | `start.zig:3`, `lib/server.zig:3` |
| Chain broken, synced | `no_path` | `no_path` |
| Restored, synced | same as original | same as original |

### Clean macOS 15.0 Guest

A `tart` 2.43.0 guest created from Apple's
`UniversalMac_15.0_24A335_Restore.ipsw`, whose SHA-1
`24fb273caae55fe9f878f8b3edc32e1be119379a` matched. With the operator's consent,
`tart` and its dependency `softnet` 0.26.0 were installed from the tap
`openai/tools`, where the formula moved from `cirruslabs/cli`. The operator
completed Setup Assistant by hand. The guest reports macOS 15.0, build
`24A335`, arm64, and had no Zig, tree-sitter, Node, npm, Homebrew, or Command
Line Tools before the archive check.

| Flow | Result |
| --- | --- |
| Archive | checksum OK; `semidx-mcp 0.1.0`; digest `79881fa8…c0bf06` |
| Homebrew 7.0.21 | release formula with only `url` pointed at the local archive; `brew install` and `brew test` exit 0; same version and digest; only `semidx` installed |
| npm 11.21.3, Node 26.15.1 from Homebrew | `npm install -g` of the local tarball; same version and digest; the `linux`/`x64` probe exits 1 with `EBADPLATFORM` |

Each installed binary then served the TypeScript and Zig session of the host
check: both paths found, `no_path` after the chain was broken, the same paths
after it was restored, exit 0, and only protocol messages on stdout.

The archive binary with `com.apple.quarantine` set was killed (exit 137) and the
desktop showed "semidx-mcp Not Opened". After `xattr -d com.apple.quarantine` it
printed its version. The release notes describe this case. The Homebrew and npm
installs carried no quarantine attribute.

### Finding

- **P3, fixed in `829eae1`, present in preview.5.** The binary wrote stdout and
  stderr at an offset it tracked itself (`File.writer`), not at the end of the
  stream. When the shell gave it a regular file that already held output, it overwrote the
  beginning: `(echo ...; semidx-mcp --version) > file`. Pipes, which MCP clients
  use for stdio, and files opened for appending were not affected. The operator
  approved the fix, `File.writerStreaming` in `src/mcp/main.zig`. A smoke test
  covers `--version`, serving, and the stderr log, and failed for each writer
  until that writer was changed. The packaged binary keeps earlier output.

### Public Texts, 2026-12-20

The operator set the GitHub description and topics and asked for a new README and
package texts. README now opens with the problem and a real answer instead of
**Follow the call path before you change the code.** The npm description,
keywords, and README, the Homebrew `desc`, and the registry description in
`scripts/package-release.sh` say the same.

The example was checked with the npm binary of the `829eae1` candidate on
apache/dubbo at `df9c5e1`, against the Java source:

| Claim | Observed |
| --- | --- |
| 14 methods named `route` | `semidx_find_definitions` total 14; one definition of `setSnapshot` |
| One proven path | `SingleRouterChain.route` is `found` through lines 150, 158, and 289; the other 13 are `no_path` |
| The unresolved call | `RouterChain.route` cites `.route` at `RouterChain.java:121`. The source calls `getSingleChain(...).route(...)` there, so the path exists and semidx did not prove it |
| Ready in about five seconds | 4,050 Java units, from process start to the first `semidx_sync` answer: 5.3, 5.4, 4.9, and 4.8 s on an Apple M4 |

The operator then asked for texts that do not favor one client. Checked with
temporary client configurations and the same binary, without calling a model:

| Client | Evidence |
| --- | --- |
| Antigravity CLI 1.5.9 | `agy mcp add` wrote the entry and `agy mcp list` shows it enabled. The start was not observed in this check |
| Claude Code 2.1.332 | `claude mcp add`, then `claude mcp list`: connected |
| Codex CLI 0.179.0 | `codex mcp add`, then `mcpServerStatus/list` of its app server: nine semidx tools |
| Cursor | Not installed here. The file and format come from its documentation |

All three installed clients also run a source build of the server on this host.

The operator accepted the texts, and the candidate was built again from
`d618152`, because they are part of the packages.

## Stage 4: Publish, 2026-12-20 And 2026-12-21

Status: complete. The operator authorized all four channels.

`dev` was pushed as `ae01d0e` and merged into `main` as `b099e57`, whose tree
equals `dev`. The annotated tag `v0.1.0` points at `d618152`, the commit the
packages were built from. Its README lacks only the line with the download size,
added in `ae01d0e`.

Public installs ran on the macOS 15.0 guest from the public addresses. Each
binary has the candidate digest `79881fa8…c0bf06` and passed the TypeScript and
Zig session of Stage 3.

| Channel | Publication | Public check |
| --- | --- | --- |
| GitHub | [`v0.1.0`](https://github.com/EugeneAbramovsky/semidx/releases/tag/v0.1.0), latest, not a prerelease | The archive downloaded without authentication equals the candidate byte for byte |
| Homebrew | `homebrew-tap` commit `299165c` | `brew install eugeneabramovsky/tap/semidx`, `brew test` exit 0 |
| npm | `semidx@0.1.0` by `eugene.abramovsky`; `latest` and `preview` both name it | `dist.shasum` `4a15c0e4…96e6c0` equals the candidate tarball; `npm install -g semidx@0.1.0` with a new cache |
| MCP Registry | `io.github.EugeneAbramovsky/semidx` `0.1.0`, published 2026-12-21T08:02:52Z | The public API returns it as active and latest, with the npm package `semidx` `0.1.0` |

`npm publish` and `npm dist-tag add` each asked for a browser confirmation. Without
a terminal npm fails with `EOTP` and hides the link, so both ran in a
pseudo-terminal. The registry token from preview.5 had expired and needed a new
`mcp-publisher login github`.

## Stage 5: Align And Close, 2026-12-21

Status: complete. The MCP reference, `MEMORY.md`, the roadmap, the backlog, and
the release notes name `0.1.0` as the published release.
[Follow-up 031](../followups/031_mcp_registry_listing_namespace_case.md) is
closed.

Not verified: Cursor, which is not installed on the build host, and an install
started from the registry listing by a client.
