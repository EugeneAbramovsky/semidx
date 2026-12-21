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
