---
title: "Release 0.1.0 progress"
doc_type: "progress_log"
lifecycle: "active"
status: "in_progress"
agent_action: "reference_for_context"
updated: "2026-12-20"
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
under `latest`. The [release notes](../releases/v0.1.0.md) are a draft until
publication. The install sections of README and the MCP reference still name
preview.5, because it is what those addresses serve today.

Built by `./scripts/package-release.sh --commit a9ca140` into `dist/0.1.0/`,
which git ignores:

| Item | Value |
| --- | --- |
| Commit | `a9ca140b54c9868f1a99d758606e34386d9f4136` |
| Target | `aarch64-macos.15.0`, ReleaseSafe, binary `minos 15.0` |
| Toolchain | Zig 0.17.1; tree-sitter 0.26.3, `minos 15.0` |
| New grammar pin | typescript `f975a62` (`typescript` and `tsx`); the other seven are those of preview.5 |
| Linked libraries | `/usr/lib/libSystem.B.dylib` |
| `bin/semidx-mcp` SHA-256 | `b7b5d12ff27512d35134eb0d44e941bd02c6bbf1ab3c32e2617179a1301df342` |
| `semidx-0.1.0-macos-arm64.tar.gz` SHA-256 | `b491081675159183f9404568c283f44aaa274dfae55f68523a9d96e33fe5412b` |
| `semidx-0.1.0.tgz` SHA-256 | `18f227628c5e37d75a437a53a8b10fe0657e58fc0e96a9001026d45aae3cb1e7` |

## Stage 3: Qualify The Candidate, 2026-12-20

Status: host checks complete except the Homebrew install. The macOS 15.0 guest
run is **not done** and waits for the operator's decision.

### Host Gates

On a fresh clone at `a9ca140`, starting with an empty Zig cache:

| Command | Result |
| --- | --- |
| `./scripts/check-zig-version.sh`, `zig fmt --check build.zig src tests` | exit 0 |
| `zig build test-core -Dgrammars-dir=/nonexistent` | 6/6 steps, 119 of 120 tests passed, 1 skipped |
| `zig build test test-mcp preview-gate` | 41/41 steps, 447 of 448 tests passed, 1 skipped, 48 `gate: hard pass`, no `gate: FAIL` |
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
| Homebrew formula | Ruby syntax OK; differs from the published formula only in `url`, `version`, and `sha256`. **Not installed:** this would change the operator's Homebrew |

### Stdio And Call Paths

The binary from the archive and the one from npm each served a session on a small
root: exit 0, 21 stdout lines, all protocol messages. All eight parsers were
available.

| State | TypeScript, `begin` to `arrive` | Zig, `beginZ` to `Server.respond` |
| --- | --- | --- |
| Original | `start.ts:3`, `lib/middle.ts:3` | `start.zig:3`, `lib/server.zig:3` |
| Chain broken, synced | `no_path` | `no_path` |
| Restored, synced | same as original | same as original |

### Finding

- **P3, open, also in preview.5.** The binary writes stdout and stderr at an
  offset it tracks itself (`File.writer`), not at the end of the stream. When the
  shell gives it a regular file that already holds output, it overwrites the
  beginning: `(echo ...; semidx-mcp --version) > file`. Pipes, which MCP clients
  use for stdio, and files opened for appending are not affected. The likely fix
  is `File.writerStreaming` in `src/mcp/main.zig`. It needs a new candidate, so
  it is left to the operator.

### Remaining

1. Operator decision on the clean macOS 15.0 guest: `tart` is not installed on
   the build host.
2. Homebrew install check, in that guest or on the host.
3. Stage 4 needs explicit authorization.
