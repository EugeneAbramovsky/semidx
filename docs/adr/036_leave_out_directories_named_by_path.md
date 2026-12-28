---
title: "Leave out directories named by path"
doc_type: "adr"
lifecycle: "accepted"
status: "accepted"
agent_action: "reference_for_context"
updated: "2026-12-27"
---

# 036: Leave Out Directories Named By Path

## Feature Or Dependency

Source discovery of the MCP preview
([ADR 005](005_add_zig_frontend_and_local_mcp_preview.md)). Discovery skips a
fixed list of directory names and reads no ignore files. In a repository that
keeps generated copies of its own source elsewhere, the copies are indexed: of
476 source units in the AISymphony working copy, 199 lay in `data` and `tmp`,
which git ignores, and a question by name returned mostly copies (backlog
item 10).

## Decision

1. `semidx-mcp --exclude <dir>`, repeatable, names a directory relative to
   `--root` that no scan enters. It matches one path, not a name: `data` does
   not touch `src/data`. The built-in names stay excluded.
2. A directory left out this way joins `omitted_directories` of the scan, like
   one left out by name. Frontend rules that need a complete directory therefore
   see the gap, and the source-state identity of
   [ADR 014](014_distinguish_snapshot_analysis_from_working_copy_sync.md) covers
   it. The encoding of the identity does not change.
3. Full `semidx_health` lists each configured directory as `excluded`, with
   `skipped` telling whether the scan of that call met it. The server also
   writes to stderr at start when one matches nothing.
4. A closed root inside an excluded directory is refused at start: declaring the
   root promises that all of it is seen.

## Rationale

Reading `.gitignore` was the alternative. It needs nested files, negation,
`.git/info/exclude`, and the user's global file to agree with git, and an ignored
file can still be source a developer wants to ask about. An index that silently
follows another tool's rules would also be harder to explain than one that lists
what it was told to leave out. It stays possible later.

`skipped` comes from the walk itself, not from a separate look at the path. On a
case-insensitive file system `Data` would open the directory `data`, while the
walk compares names exactly and would still index it.

## Constitutional Decision Test

1. The graph stays the source of truth: the option changes which source is read,
   not what is claimed about it.
2. Nodes are unchanged.
3. Facts, unresolved, and approximate claims stay distinct. A call into an
   excluded directory stays unresolved.
4. Identity and edit correspondence are unchanged.
5. Language meaning is unchanged.
6. Operation stays local, and no dependency is added.

## Consequences

- A definition in an excluded directory is unknown to the graph. "No callers"
  covers only what is indexed, as before.
- The setting belongs to the server's launch arguments, so each repository needs
  its own entry in the client's configuration.

## Verification Evidence

Measured on 2026-12-27 on the AISymphony working copy:

| | Without | `--exclude data --exclude tmp` |
| --- | ---: | ---: |
| Source units | 476 | 277 |
| Start to first sync | 1,411 ms | 361 ms |
| Answer to `semidx_references` for `ask`, name alone | 6,735 characters | 2,034 characters |

`src/mcp/root.zig` tests the match by path, a deeper directory of the same name,
a change inside the excluded directory, a sync with work to do, the health
report, and the refused closed root.
