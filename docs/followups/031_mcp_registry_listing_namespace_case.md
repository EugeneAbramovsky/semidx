---
title: "MCP Registry listing and the namespace case"
doc_type: "follow_up"
lifecycle: "completed"
status: "completed"
agent_action: "historical_reference_only"
updated: "2026-12-21"
---

# MCP Registry Listing And The Namespace Case

## Classification

`release_readiness`

## Source

[Plan 037](../plans/037_first_installable_mcp_preview.md) Stage 3, recorded in
the [MCP Registry failure](../reports/037_first_installable_mcp_preview_progress.md#mcp-registry-failure)
of its progress log.

## Current Behavior

`semidx` `0.1.0-preview.5` is published on GitHub Releases, npm and Homebrew,
but has no MCP Registry listing. `mcp-publisher publish` returned 403 for
`io.github.eugeneabramovsky/semidx`: the GitHub account `EugeneAbramovsky` may
publish only `io.github.EugeneAbramovsky/*`, and the registry compares the
namespace case-sensitively. The published npm package declares the lowercase
name as `mcpName`, and an npm version cannot be changed.

`scripts/package-release.sh` now writes `io.github.EugeneAbramovsky/semidx`
into both the npm `mcpName` and `server.json`.

## Why Deferred

The operator chose to list the server with the next preview rather than
publish a new version only to correct the name.

## Acceptance Direction

Use a plain `0.x.y` product version for the next public release, with a `v`
prefix only in the Git tag. For the existing `0.1.0` line, `v0.1.0` follows
`v0.1.0-preview.5` in SemVer order. Choose the release number when its changes
are known. The npm `preview` dist-tag used by the current install instructions
is independent of the version suffix and can point to a plain `0.x.y` release.
Keep the published tags and versions as recorded. [SemVer 2.0.0](https://semver.org/)

Build the npm package and `server.json` with the corrected name. Check that
the package version and both `server.json` version fields match the product
version. Publish the npm version before the registry entry. Then
run `mcp-publisher validate` and `mcp-publisher publish`, authenticated as
`EugeneAbramovsky`, and confirm that the public registry entry names the
exact npm version. Close this follow-up with that release's evidence.

[Idea 014](../ideas/014_mcp_registry_listing_through_an_mcpb_bundle.md)
proposes an MCPB bundle as a way to list preview.5 earlier and to list npm
and MCPB together from the next preview. It is not planned.

## Required Tests

- The packed `package.json` and `server.json` carry the same name, with its
  case.
- `mcp-publisher validate` accepts `server.json` before publication.
- After publication, the registry API returns the entry with the npm package
  and version, and installing that version gives the release's binary digest.

## Resolution

Closed by [Plan 040](../plans/040_release_0_1_0.md). The registry lists
`io.github.EugeneAbramovsky/semidx` `0.1.0` with the npm package `semidx` `0.1.0`,
and installing that version gives the release's binary digest
([evidence](../reports/040_release_0_1_0_progress.md#stage-4-publish-2026-12-20-and-2026-12-21)).
