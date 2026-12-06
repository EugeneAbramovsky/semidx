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
| Unsupported platform fails clearly | npm installs a binary that cannot run | Install smoke | `npm install --os=linux --cpu=x64` of the tarball fails with `EBADPLATFORM` | Forced install is out of scope | Stage 2 npm record |
| Clean MCP stdout | A launcher or install message reaches stdout | Stdio smoke | `zig build test-mcp` and a stdio session through each installed binary | Any non-protocol stdout line | Stage 2 stdio record |
| Call path through a real client | The installed server cannot trace a cross-file path in Claude Code | Runtime smoke with the client | `semidx_sync`, endpoint lookup, `semidx_call_path` with file and line per step | Broken chain reports no exact path, then recovers | Stage 2 client record |
| Swift analyzer qualified | Plan 034 fix cycle 2 is wrong | Independent review | Recheck of the plugin reproduction and its positive control | The tag waits until it passes | Plan 034 log |
