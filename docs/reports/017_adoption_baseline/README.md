# Plan 017 Artifact Directory

Machine-readable inputs, prompts, client-profile records, and sanitized
measurement outputs for
[Plan 017](../../plans/017_adoption_baseline_and_priority_selection.md).
Lifecycle and workflow status are owned by the companion progress log:
[`../017_adoption_baseline_and_priority_selection_progress.md`](../017_adoption_baseline_and_priority_selection_progress.md).

## Files And Schemas

| File | Schema / format | Contents |
| --- | --- | --- |
| `manifest.json` | `017-manifest-v1` | Pinned corpus commits and inventories, measured source commit SHA, immutable `ReleaseFast` binary SHA-256, build mode, Zig version, OS/arch, RAM, `H`, parser pins, client versions, protocol era, fixed budgets, and lane readiness sub-statuses. |
| `cards.json` | `017-cards-v1` | Deterministic selection seed (`017-v1`), candidate lists and rejection reasons, frozen scopes (up to 20 files, `<= 65,536` bytes), six paired cards, six scripted replay cards, source oracles, forbidden targets, tool expectations, semantic-boundary probes, and canonical replay parameters. |
| `edits.json` | `017-edits-v1` | Exact body-only edit records for all four `edit` cards: root-relative path, initial SHA-256, byte offset, delete length, replacement UTF-8 bytes, final SHA-256, and inverse operation. |
| `001_prompts.md` | Narrative (YAML frontmatter) | Frozen shared prompt, manual suffix, assisted suffix, and exact task questions for the six paired cards. |
| `002_client_profiles.md` | Narrative (YAML frontmatter) | Installed client versions, isolation requirements, consent scope, and blocked-lane status for real MCP clients. |
| `stage2_probe_summary.json` | `017-probe-summary-v1` | Sanitized Stage 2 local capacity/completeness probe results across all five corpora on the frozen server and driver. |
| `stage2_replay_summary.json` | `017-replay-summary-v1` | Sanitized Stage 2 local startup and canonical 12-card replay metrics (including per-op quantiles, truncation counts, RSS, and edit checks). |
| `stage2_hadoop_edit_repeat_summary.json` | `017-replay-summary-v1` | Single confirmation repeat reproducing the `hadoop-edit` `4 GiB` server RSS cap hit. |
| `memory_calibration.json` | `017-memory-calibration-v1` | Stage 3 `dubbo` pilot timings, formula inputs, `derived_N` (`1000`), and `pilot_churn` RSS-cap hit record (committed before measured runs). |
| `stage3_memory_summary.json` | `017-memory-summary-v1` | Stage 3 `dubbo` measured lane outcomes: two churn runs hitting `server_rss_cap_exceeded`, `1,000`-cycle unchanged control (`+3.37 MiB`), and fresh-server comparison. |
| `memory_fix_20f6a5c/` | as above | Separate data set on the server of `20f6a5c`, which returns freed memory on macOS: its manifest, both edit cards, calibration, and memory lane. Not to be mixed with the `f99ce8b` records. |
| `runs.jsonl` | JSONL | Sanitized per-operation/per-session records (written during Stages 2–3). |
| `scores.csv` | CSV | Per-session TP/FP/FN, outcome classifications, and timing/byte accounting (written during Stage 2). |
| `003_summary.md` | Narrative (YAML frontmatter) | Aggregates, exclusions, censoring reasons, and Stage 4 decision summary. |

## Units, Provenance, And Privacy Rules

- Byte sizes are exact UTF-8/wire bytes; durations are monotonic nanoseconds
  (with milliseconds/seconds formatted only in prose tables); RSS values are
  bytes sampled every 250 ms for the server child PID (separate from driver RSS).
- No absolute host paths, home-directory paths, temporary-directory paths,
  raw session logs, credentials, or full upstream source files are committed here. Use
  `<LOCAL_ROOTS_JSON>`, `<IMMUTABLE_SERVER_BIN>`, and `<IMMUTABLE_DRIVER_BIN>`
  placeholders in committed commands and records.
- Machine-readable inputs are reconstructed from the pinned upstream Git commits
  plus these committed manifests and recipes.
