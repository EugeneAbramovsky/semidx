---
title: "Adoption baseline and priority selection progress"
doc_type: "progress_log"
lifecycle: "active"
status: "in_progress"
agent_action: "reference_for_context"
updated: "2026-12-26"
---

# 017: Adoption Baseline And Priority Selection Progress

Companion log for
[Plan 017](../plans/017_adoption_baseline_and_priority_selection.md).
Reproducible inputs and structured records live under
[`docs/reports/017_adoption_baseline/`](017_adoption_baseline/README.md).

## Readiness Gate And Sub-Statuses (2026-12-26)

| Item | State |
| --- | --- |
| Starting revision | `2c1c8a1823dd9c2305de18e4c51a191a1a285d89` on `dev`, clean working tree |
| Operator priority decision | Resumed Plan 017 as the next priority after Plan 043 closure. Kept `AISymphony`'s `backlogChanged` boundary as the leading candidate for a separate [Idea 015](../ideas/015_cross_language_edges.md) pilot (target: one query establishing sender, transport, and receiver, reducing manual reads from two to zero while preserving accuracy and fresh-index parity after edits). |
| Plan refresh | Updated the pinned Zig reference from `0.16.0` to `.zigversion` (`0.17.1`) and noted product version `0.2.0` on post-Plan-043 `dev`. Frozen Java/Zig replay templates, prompts, corpus commits, and Stage 4 decision rules remain unchanged. |
| `local_inputs` | `in_progress` (Stage 0 building pinned `ReleaseFast` binary, cloning pinned external corpora, selecting deterministic cards, and recording `manifest.json`, `cards.json`, and `edits.json`) |
| `stage_1_driver` | `planned` (follows Stage 0 freeze) |
| `hosted_agent_and_client_lanes` | `blocked` (missing explicit user transmission consent naming provider, model, corpora, and allowed data, plus verified isolated runner profiles) |

## Stage 0: Establish An Executable Experiment

Status: **in_progress** (2026-12-26).
