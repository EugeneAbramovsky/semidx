---
title: "First installable MCP preview"
doc_type: "plan"
lifecycle: "completed"
status: "completed"
agent_action: "historical_reference_only"
updated: "2026-12-06"
---

# 037 First Installable MCP Preview

Release a macOS arm64 preview that a developer can install and connect to
Claude Code in two commands. Prove that the installed MCP server can trace a
cross-file call path in a working copy and show the file and line of each step.
Use `v0.1.0-preview.5` as the candidate tag and `EugeneAbramovsky/semidx` as the
canonical upstream. Create the [progress log](../reports/037_first_installable_mcp_preview_progress.md)
when execution starts.

[Plan 005](005_mcp_preview_release_readiness.md) owns the previous source-built
preview gate. This plan distributes the current local stdio server with its
bundled analyzers. [Plan 035](035_clojure_development_tools_and_optional_packages.md)
owns Clojure developer tools and [Plan 036](036_on_demand_language_analyzer_packages.md)
owns analyzer installation on demand. Both can use this distribution later.
Other platform builds and a stable semantic contract are outside this release.

## Distribution

| Channel | Planned identifier and payload |
| --- | --- |
| GitHub Releases | `EugeneAbramovsky/semidx` at `v0.1.0-preview.5`. Versioned macOS arm64 archive containing `bin/semidx-mcp`, license notices, and published SHA-256 for the archive. |
| npm | `semidx` under the `preview` dist-tag. Package the same native binary for macOS arm64 and expose `semidx-mcp` via `bin`. Forward arguments, stdio and exit status. The install places the binary on disk and the launcher uses that artifact on subsequent starts. |
| Homebrew | `eugeneabramovsky/tap/semidx`. Verify the exact GitHub release archive digest and install `semidx-mcp` into `bin`. |
| MCP Registry | `io.github.EugeneAbramovsky/semidx` pointing to the exact npm package version, with stdio and the repository root argument documented. The registry namespace is case-sensitive and the npm `mcpName` must match it, so the listing starts with the first preview after `0.1.0-preview.5`, whose immutable npm package carries the lowercase name. |

Check the tag, npm package name, tap and MCP Registry identifier before
publication. If the short npm name is unavailable, record the conflict and
confirm the publisher-controlled scoped name before publishing. Match the
tag, binary product version, release assets and package references. Keep
`semantic_contract_version: null` in the MCP preview.
[npm dist-tags](https://docs.npmjs.com/cli/v11/commands/npm-dist-tag/) ·
[Homebrew taps](https://docs.brew.sh/How-to-Create-and-Maintain-a-Tap) ·
[MCP Registry publishing](https://github.com/modelcontextprotocol/registry/blob/main/docs/modelcontextprotocol-io/quickstart.mdx)

## Stages

### Stage 1 — Prepare The Release Artifact

Record the target commit, Zig pin, parser pins, build command, target
architecture and intended minimum macOS version. Build ReleaseSafe from a
clean candidate with pinned local parser inputs. Add a repeatable packaging
command for the archive and its checksum. Prepare release notes that state
which platform was verified and describe preview coverage and limits. Prepare
the npm tarball, the Homebrew formula, and the MCP Registry manifest from that
same artifact. Packaging work can proceed while the Swift recheck is pending.

### Stage 2 — Qualify The Installed Preview

For the candidate with the current Swift analyzer, require independent
verification of the build-tool plugin reproduction and its positive control
before tagging the release. Record the outcome and the exact revision.
[Plan 034 review](../reports/034_cross_file_call_paths_for_all_preview_languages_progress.md#independent-recheck-of-fix-cycle-1-2026-12-06) ·
[Swift fix cycle 2](../reports/034_cross_file_call_paths_for_all_preview_languages_progress.md#review-fix-cycle-2-2026-12-06)

Run `./scripts/check-zig-version.sh`, `zig fmt --check build.zig src tests`,
`zig build test-core` without grammar inputs, and `zig build test test-mcp
preview-gate` with the pinned local parser inputs. Install from the candidate
artifacts on a clean macOS arm64 environment with the oldest macOS version
the release will advertise. Exercise the archive and Homebrew flow without Zig,
Tree-sitter or Node installed. Before publication, use the candidate archive
from a local file URL in the test formula and preserve its release checksum.
Exercise the npm flow by installing the candidate tarball with supported Node
and npm available. Confirm the executable version, matching binary digests,
a clear failure on an unsupported platform, and clean MCP stdout.

From the installed binary, connect Claude Code to a separate fixture working
copy. Execute `semidx_sync`, look up both endpoints, then run
`semidx_call_path` and check the reported file and line for each step. Break
the chain, sync, confirm the absence of an exact path, then restore it and
confirm recovery. Record the install commands, toolchain and client versions,
binary digests, and outcomes in the progress log.

### Stage 3 — Publish And Verify The Public Install Paths

With publication authorized for the confirmed destinations, publish the
GitHub Release and attach the verified artifacts. Publish the working npm
preview promptly after the release. Publish the Homebrew formula and the
MCP Registry listing once their referenced artifacts are live. Check the
observed publisher, tag, checksum, version and install behavior from the
public addresses. Record the outcome per channel. If an upload or registry
submission fails, retain the verified artifacts and resume the failed channel
with the same version and bytes. Use a new version for a content correction
after publication.

### Stage 4 — Put The Verified Quick Start At The Top Of README

Lead with **Follow the call path before you change the code.** Describe the
local code graph in one sentence. Show the two commands that were verified,
run from the root of the repository the user wants to index.

```sh
brew install eugeneabramovsky/tap/semidx
claude mcp add --transport stdio --scope local semidx -- "$(command -v semidx-mcp)" --root "$PWD"
```

Follow with a short prompt asking the agent to trace calls between two
symbols and show the file and line of each step. Link to the existing
three-step Apache Dubbo path as a real example. Keep a compact list of the
seven bundled languages near the top, with detailed scores and scope in the
capability matrix. Keep build-from-source and other client instructions below
the two-command quick start. Use measured results for performance claims.
[Claude Code stdio setup](https://code.claude.com/docs/en/mcp#option-3-add-a-local-stdio-server) ·
[Dubbo evidence](../reports/032_bounded_call_paths_for_impact_analysis_progress.md#stage-3-qualify-the-candidate-budget-2026-12-05) ·
[Capability matrix](../spec/capability_matrix.md)

## Closure

Acceptance requires one version and binary across the public install paths,
a verified two-command install and connect experience, and a working example
from the installed package. Update the MCP reference, release notes and
`MEMORY.md` to match the shipped platform and installation options. Run the
plan status, register and README stewardship checks. Complete the plan and
progress log together once the release and public reads are verified.
