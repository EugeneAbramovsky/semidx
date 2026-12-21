---
title: "List semidx in the MCP Registry through an MCPB bundle"
doc_type: "idea"
lifecycle: "concept"
status: "proposed"
agent_action: "use_as_input_for_future_plan_only"
updated: "2026-12-06"
summary: "Ship an MCPB bundle of the released macOS arm64 binary so the MCP Registry can list semidx without a new npm version, and list npm and MCPB together from the next preview."
origin: "conversation"
claims: "partly_checked"
claims_as_of: "2026-12-06"
related: ["docs/followups/031_mcp_registry_listing_namespace_case.md", "docs/plans/037_first_installable_mcp_preview.md", "docs/releases/v0.1.0-preview.5.md", "scripts/package-release.sh", "docs/ideas/013_mcp_catalog_distribution.md"]
conflicts: "Plan 037 chose an MCP Registry entry that points to the exact npm package version; an MCPB-only entry for preview.5 departs from that."
promote_when: "The operator wants a registry listing before the next preview, or decides that the next preview should also ship an MCPB bundle."
---

# 014: List semidx In The MCP Registry Through An MCPB Bundle

## Problem

The npm route described below has worked since `0.1.0`, which the registry lists.
What remains of this idea is shipping an MCPB bundle beside npm.

`0.1.0-preview.5` has no MCP Registry listing
([Follow-up 031](../followups/031_mcp_registry_listing_namespace_case.md)).
The registry refused the npm package because its `mcpName` is
`io.github.eugeneabramovsky/semidx` while the account may publish only
`io.github.EugeneAbramovsky/*`. The npm version cannot change, so the npm
route waits for the next preview.

## Proposal

Build `semidx-0.1.0-preview.5-macos-arm64.mcpb` from the released binary
(`ce039061…e4e55a`), qualify it in a client that installs MCPB bundles,
attach it to the existing `v0.1.0-preview.5` release without touching its
current assets, and register `io.github.EugeneAbramovsky/semidx` at
`0.1.0-preview.5` with that bundle as its only package. From the next
preview, `scripts/package-release.sh` would build the bundle too, and one
registry entry would list the npm package and the bundle.

Steps a plan would need:

1. Write the bundle manifest from the MCPB specification: a binary server,
   darwin only, and a user-chosen repository directory passed as `--root`.
2. Install the bundle in a client such as Claude Desktop on macOS 15 and
   reach a call path. Check Gatekeeper, since the binary is ad hoc signed and
   not notarized.
3. Attach the bundle and publish the registry entry, then check the public
   entry, the asset digest and the install from the public URL.
4. Add the bundle to the packaging script and close Follow-up 031 with the
   next preview's combined entry.

## Facts Checked

Read on 2026-12-06 from the `main` branch of
[modelcontextprotocol/registry](https://github.com/modelcontextprotocol/registry):

- The npm validator compares the package's `mcpName` with the server name
  using `!=`, and the namespace permission uses `strings.HasPrefix`; both are
  case-sensitive.
- An MCPB package needs an `https` release-asset URL on GitHub or GitLab that
  contains `mcp`, and a `fileSha256`. The registry does not download the file,
  compare the hash, check the server name, the repository owner, the platform
  or the file format. MCP clients verify the hash before installing.
- `packages` may list up to 16 distinct packages. Ownership is checked for
  each, in order, and the first failure rejects the whole publish, so an
  entry for preview.5 cannot include its npm package.

Not checked: the MCPB manifest schema, how clients install and start a
bundled binary, and how Gatekeeper treats it.
