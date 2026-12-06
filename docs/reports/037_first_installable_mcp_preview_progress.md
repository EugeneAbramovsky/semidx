---
title: "First installable MCP preview progress"
doc_type: "progress_log"
lifecycle: "active"
status: "in_progress"
agent_action: "reference_for_context"
updated: "2026-12-06"
---

# 037: First Installable MCP Preview Progress

Progress log for
[Plan 037](../plans/037_first_installable_mcp_preview.md).

## Preconditions And Plan Readiness Gate, 2026-12-06

| Item | State |
| --- | --- |
| Starting revision | `e63e976` on `dev`, clean working tree, 22 commits ahead of `origin/dev` |
| Toolchain | Zig 0.17.1 (`.zigversion`); tree-sitter runtime 0.26.3 from the Homebrew prefix `/opt/homebrew/opt/tree-sitter` |
| Build host | macOS 27.2.1 (`26B131`), arm64, Xcode SDK 27.2 |
| Existing tags | `v0.1.0-preview.1` to `v0.1.0-preview.4` on `origin`; no GitHub Release exists for any of them |
| GitHub | `EugeneAbramovsky/semidx` is public; the authenticated account `EugeneAbramovsky` has admin rights. The tap repository `EugeneAbramovsky/homebrew-tap` does not exist yet |
| npm | The name `semidx` is unregistered (`npm view semidx` returns 404). This machine has no npm login |
| MCP Registry | The proposed name `io.github.eugeneabramovsky/semidx` falls under the GitHub namespace of the authenticated account |
| Plan 034 | `in_progress`. Review fix cycle 2 (`33d3f69`) waits for its independent recheck, which Stage 2 requires before tagging |

No hard fail remains after the operator decisions below. Every external
action has a stop and resume rule: publication waits for a separate
operator authorization, and the tag waits for the Plan 034 recheck.

Operator decisions, 2026-12-06:

- **Minimum macOS version: 15.0.** The statically linked
  `libtree-sitter.a` in the Homebrew prefix is built with `minos 15.0`
  (`vtool -show-build`), so a lower deployment target would be untrue for the
  linked runtime. The binary is built for `aarch64-macos.15.0`.
- **Clean environment: a macOS 15 virtual machine under `tart`.** It has no
  Zig, tree-sitter or Node, and runs the archive and Homebrew flows.
- **Swift recheck: an independent operator session.** This executor does not
  perform it. Stages 1 and 2 proceed up to the tag.
- **Publication: stop before Stage 3.** No push, tag, release, tap creation,
  npm publish or registry submission happens without a further explicit
  request.

Execution decisions inside the plan's boundary:

- **npm launcher without a JavaScript runtime.** The package `bin` entry
  points at the native `semidx-mcp` binary itself. npm links it into the
  `bin` directory and marks it executable, so arguments, stdio and the exit
  status reach the process unchanged and no Node code runs at start. The
  `os: ["darwin"]` and `cpu: ["arm64"]` fields make npm refuse the install on
  any other platform with `EBADPLATFORM`. This keeps repository tooling to
  `sh` and Zig ([tooling policy](../agent-policy/tooling.md#runtime-budget-for-repository-tooling)).
- **Registry arguments as two positional values.** The 2025-12-11
  `server.json` schema describes a named argument as `--flag={value}`, which
  `semidx-mcp` does not accept. The manifest declares `--root` and the
  repository path as two positional arguments instead.
- **Packaging tool.** `scripts/package-release.sh` is POSIX `sh`. It builds
  from `git archive` of a named commit, so uncommitted files cannot reach the
  artifact. It requires `npm` only for `npm pack`, and fails loudly when
  absent.

## Risk Matrix

| Requirement / guarantee | Failure risk | Lowest sufficient level | Boundary proof | Negative or bypass case | Evidence |
| --- | --- | --- | --- | --- | --- |
| One version across tag, binary, assets and packages | The npm, formula or registry version drifts from `--version` | Runtime smoke on each installed binary | `semidx-mcp --version` from each install path | A package built from a different commit or version | Stage 2 install table |
| Same bytes on every channel | npm or Homebrew installs a different binary | Digest comparison | SHA-256 of each installed `semidx-mcp` against the archive copy | An npm tarball repacked from another build | Stage 2 digest table |
| Runs without build tools | The binary loads a dynamic library from Homebrew tree-sitter or needs Zig | Runtime smoke in a clean VM | `otool -L` lists only system libraries; the VM run starts and answers | VM has no Zig, tree-sitter or Node | Stage 2 VM record |
| Minimum macOS 15 | The binary or a linked object requires a newer macOS | Runtime smoke on macOS 15 | `vtool -show-build` reports `minos 15.0`; the VM runs it | Build host is macOS 27 | Stage 1 artifact record, Stage 2 VM record |
| Unsupported platform fails clearly | npm installs a binary that cannot run | Install smoke | npm run with `process.platform` and `process.arch` overridden to another platform refuses the tarball with `EBADPLATFORM` | Forced install is out of scope | Stage 2 npm record |
| Clean MCP stdout | A launcher or install message reaches stdout | Stdio smoke | `zig build test-mcp` and a stdio session through each installed binary | Any non-protocol stdout line | Stage 2 stdio record |
| Call path through a real client | The installed server cannot trace a cross-file path in Claude Code | Runtime smoke with the client | `semidx_sync`, endpoint lookup, `semidx_call_path` with file and line per step | Broken chain reports no exact path, then recovers | Stage 2 client record |
| Swift analyzer qualified | Plan 034 fix cycle 2 is wrong | Independent review | Recheck of the plugin reproduction and its positive control | The tag waits until it passes | Plan 034 log |

The unsupported-platform row was first planned as `npm install --os=linux
--cpu=x64`. npm 11.11.0 installed the tarball under those flags, which select
optional dependencies and do not override the platform check for the package
itself, so the row now names the probe Stage 2 ran.

## Stage 1 — Prepare The Release Artifact, 2026-12-06

Status: complete for the candidate below. A rebuild is needed only if the
Plan 034 recheck changes the source.

Changes:

- `60664a1` sets the product version to `0.1.0-preview.5` in `build.zig.zon`,
  in the pinned expectation of `tests/mcp_smoke_test.zig`, and in the version
  lines of the [MCP reference](../mcp/local_preview.md) and the
  [capability matrix](../spec/capability_matrix.md).
- `0a1af6b` adds [`scripts/package-release.sh`](../../scripts/package-release.sh)
  and ignores its `dist/` output. The script exports the commit with
  `git archive`, checks the Zig pin, every grammar checkout against its pin
  in `setup-tree-sitter-grammars.sh`, and the `minos` of `libtree-sitter.a`.
  It builds `zig build install -Doptimize=ReleaseSafe
  -Dtarget=aarch64-macos.15.0`. It checks that the binary is arm64 only,
  has `minos 15.0`, links only `/usr/lib` libraries, has a valid signature
  and reports the version. It then writes the archive and its checksum, the
  npm tarball (checking that its binary has the archive binary's digest),
  the Homebrew formula for the release URL and a copy reading the local
  archive, the MCP Registry `server.json`, and `BUILD_INFO.txt`. Third-party
  notices cover the Zig standard library, the tree-sitter runtime, and the
  seven grammars (MIT, Apache-2.0 with its `NOTICE` for Elixir, CC0-1.0 for
  Clojure).
- [Release notes draft](../releases/v0.1.0-preview.5.md) with platform,
  install channels, changes since preview.4, data boundary and limits.

Candidate, built by `./scripts/package-release.sh` from `0a1af6b` into
`dist/0.1.0-preview.5/` (kept outside git until publication):

| Item | Value |
| --- | --- |
| Commit | `0a1af6b456e39ad8ad8b44cabcb41e54fa43bcc0` |
| Target | `aarch64-macos.15.0`, ReleaseSafe, binary `minos 15.0` |
| Zig | 0.17.1 |
| tree-sitter runtime | 0.26.3, `libtree-sitter.a` `minos 15.0` |
| Grammar pins | clojure `e43eff8`, java `e10607b`, zig `6479aa1`, python `293fdc0`, elixir `e2d9e6e`, kotlin `77dd60e`, swift `82bb3a5`; all checkouts clean |
| Linked libraries | `/usr/lib/libSystem.B.dylib` |
| `bin/semidx-mcp` SHA-256 | `e8ddd7ab9ab31a25f4bfed9af7061a0a274c4a1db418b853db7a2e7ab14a7d20` (13,747,976 bytes) |
| `semidx-0.1.0-preview.5-macos-arm64.tar.gz` SHA-256 | `868129d758657ab6651241984498845b4763d3cb2ef0c15982583c3f4949fe29` |
| `semidx-0.1.0-preview.5.tgz` SHA-256 | `6c752c6301c4890641f4719bbdbdf66ae438fda7536d04b8c8cfed052e76fadd` |

The build is not bit-for-bit reproducible. Two trial builds of `60664a1`
produced binaries that differ in about 920,000 bytes. The debug map names
object files in the temporary build directory, and stripping it with
`strip -S` still leaves different code bytes. The plan does not require
reproducibility, so the candidate is identified by the bytes of one run, and
those bytes are what every channel ships. The release notes state the limit.

Script checks: `--help` prints the header, an unknown argument exits 1, and
a non-empty output directory exits 1 before building.
