---
title: "MCP Registry listing and the namespace case"
doc_type: "follow_up"
lifecycle: "active"
status: "open"
agent_action: "use_as_input_for_future_plan_only"
updated: "2026-12-06"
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

With the next preview, build the npm package and `server.json` with the
corrected name and publish the npm version before the registry entry. Then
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
