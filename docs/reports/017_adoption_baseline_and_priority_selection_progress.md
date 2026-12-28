---
title: "Adoption baseline and priority selection progress"
doc_type: "progress_log"
lifecycle: "active"
status: "in_progress"
agent_action: "reference_for_context"
updated: "2026-12-27"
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
| Measured baseline commit | `f99ce8b42aa79b380a2c0348881f7f29647260dd` (docs-only kickoff over `2c1c8a1`; code identical) |
| Operator priority decision | Resumed Plan 017 as the next priority after Plan 043 closure. Kept `AISymphony`'s `backlogChanged` boundary as the leading candidate for a separate [Idea 015](../ideas/015_cross_language_edges.md) pilot (target: one query establishing sender, transport, and receiver, reducing manual reads from two to zero while preserving accuracy and fresh-index parity after edits). |
| Plan refresh | Updated the pinned Zig reference from `0.16.0` to `.zigversion` (`0.17.1`) and noted product version `0.2.0` on post-Plan-043 `dev`. Frozen Java/Zig replay templates, prompts, corpus commits, and Stage 4 decision rules remain unchanged. |
| `local_inputs` (Stage 0) | **`ready`** (`manifest.json`, `cards.json`, `edits.json`, `001_prompts.md`, `002_client_profiles.md`, immutable `ReleaseFast` binary, and all 5 disposable corpus roots verified) |
| `stage_1_driver` | **`completed` (frozen)** (`9abac539e5fb56f3eeee27aa55f9fd14acfc30cc`; opt-in `adoption-measure` and `test-adoption-measure` verified; ordinary lanes unchanged; immutable driver binary SHA-256 `3a019fa620fcef722d592fab04d5c5697ec3cc45537ea5f51b4ab66afaefe58f`) |
| `hosted_agent_and_client_lanes` | **`blocked`** (missing explicit user transmission consent naming provider, model, corpora, and allowed data, plus verified isolated runner profiles) |
| `local_stage_2_and_3_measurements` | **`completed`** (frozen `f99ce8b` server + frozen `9abac53` driver; `hadoop-edit` hit `4 GiB` `H` twice; `dubbo` churn hit baseline-relative RSS cap in pilot + both measured runs while `1,000`-cycle control grew `+3.37 MiB`) |

## Stage 0: Establish An Executable Experiment

Status: **completed for local inputs; hosted agent/client lanes blocked** (2026-12-26).

### Build, Toolchain, And Host Verification

- Host: `Darwin 27.2.0 arm64` (`RELEASE_ARM64_T8132`), physical RAM
  `17,179,869,184` B (`16 GiB`), server RSS ceiling
  `H = min(25% RAM, 8 GiB) = 4,294,967,296` B (`4 GiB`).
- Installed clients (presence only): `claude 2.1.332`, `codex-cli 0.179.0`.
- Product version (`build.zig.zon`): `0.2.0`; Zig `0.17.1`.
- Parser pins (`scripts/setup-tree-sitter-grammars.sh`,
  `scripts/tree-sitter-translate-c.rev`): recorded in
  [`manifest.json`](017_adoption_baseline/manifest.json).
- Immutable binary: `<IMMUTABLE_SERVER_BIN>` (`ReleaseFast`), SHA-256
  `63b1ab8fa14f914c7da3368d20e2416eced9c5cf3870763571cd631b2a607b2e`.

| Command | Exit | Outcome |
| --- | --- | --- |
| `./scripts/check-zig-version.sh` | `0` | `Zig version 0.17.1 matches semidx target` |
| `zig build -Doptimize=ReleaseFast --summary all` | `0` | `22/22 steps succeeded` |
| `zig build test -Doptimize=ReleaseFast --summary all` | `0` | `31/31 steps succeeded; 589/590 tests passed (1 skipped)` |
| `zig build preview-gate -Doptimize=ReleaseFast --summary all` | `0` | `22/22 steps succeeded; 7/7 tests passed` (`dogfood` recovery over `154` units: `32` one-shot / `28` rebuilds, `32` sticky / `29` rebuilds) |

### Pinned Corpora Verification

| Corpus | Pinned commit | Role | Tracked language files | Tracked bytes | `pom.xml` | Match |
| --- | --- | --- | ---: | ---: | ---: | --- |
| `petclinic` | `818c4136ea971c21674525f9053de0d9c7ad8cfe` | Paired tasks + replay | `50` | `138,117` | `1` | Exact |
| `dubbo` | `df9c5e13bc014ef492ec20824f8623a5e092a5b1` | Paired tasks + replay + memory | `4,050` | `18,446,742` | `119` | Exact |
| `hadoop` | `8545d5e3a949746f5f23a9587d5cad8e72d2e741` | Completeness + replay | `12,624` | `108,974,540` | `121` | Exact |
| `camel` | `3ebbf2fd4b7d3a2231f36afc45d831e9c75953d8` | Known-boundary probe only | `27,326` | `165,655,631` (blob) | `716` | Exact (`+12,683` B on disk from 4 `docs/components/modules/ROOT/examples/` symlinks; `semidx` never follows symlinks) |
| `semidx` | `f99ce8b42aa79b380a2c0348881f7f29647260dd` | Scripted control replay | `104` (`.zig`) | `3,747,064` | — | Clean `git archive` |

### Selection-Rule Revisions Applied Before Freezing Cards

No `semidx` output was consulted during selection or oracle verification.

1. **`semidx` control 64 KiB waiver:** Every multi-file `src/` directory in
   `semidx` exceeds 64 KiB (`src/source` `79,219` B, `src/core` `241,004` B,
   `src/mcp` `562,565` B, `src/` `846,852` B, `src/frontends` `1,487,713` B);
   only `src/frontend/` fits (`31,231` B, 1 file). Because `semidx` runs
   scripted replay only (no agent sessions), the 64 KiB agent-scope byte cap
   was waived for `semidx` only while keeping deterministic hash order,
   20-file lexical subtree scope, target-in-scope check, top-level `fn` rule,
   and 1–10 direct call occurrences.
2. **Candidate inspection cap `50` → `100` files:** In `hadoop`, candidates
   `[0..49]` yielded `0` eligible non-overridden direct-call declarations
   (`29/50` exceeded 64 KiB or missed the 20-file lexical slice; `21/50` were
   enums, `package-info.java`, exceptions, DTOs, or `@Override` methods).
   Raising the cap uniformly to `100` files left `petclinic`, `dubbo`, and
   `semidx` unchanged (all qualify within `[0..4]`) and qualified 3 static
   methods in `hadoop` candidate `[58]` (`DockerCommandExecutor.java`).

### Frozen 12 Cards (Exact Oracles In `cards.json` And `edits.json`)

| Card ID | Role | Target | Scope (files / bytes) | Direct occurrences |
| --- | --- | --- | --- | --- |
| `petclinic-locate` | Paired + replay | `OwnerController.addPaginationModel` (`L124`) | `12 / 34,377 B` | 1 (`L121`, context) |
| `petclinic-impact` | Paired + replay | `OwnerController.findPaginatedForOwnersLastName` (`L133`) | `12 / 34,377 B` | 1 (`L107`) |
| `petclinic-edit` | Paired + replay | `PetController.updatePetDetails` (`L186`) | `12 / 34,377 B` | 1 (`L168` pre / `L168` post; edit @ byte `5973`) |
| `dubbo-locate` | Paired + replay | `CertScopeModelInitializer.isSupported` (`L27`) | `7 / 29,590 B` | 1 (`L40`, context) |
| `dubbo-impact` | Paired + replay | `RandomLoadBalance.needWeightLoadBalance` (`L108`) | `7 / 38,466 B` | 1 (`L60`) |
| `dubbo-edit` | Paired + replay | `SpringXmlConfigTest.startProvider` (`L52`) | `4 / 18,546 B` | 1 (`L60` pre / `L61` post; edit @ byte `1993`) |
| `hadoop-locate` | Replay only | `DockerCommandExecutor.executeDockerCommand` (`L75`) | `15 / 45,697 B` | 1 (`L188`, context) |
| `hadoop-impact` | Replay only | `DockerCommandExecutor.parseContainerStatus` (`L137`) | `15 / 45,697 B` | 1 (`L118`) |
| `hadoop-edit` | Replay only | `DockerCommandExecutor.executeStatusCommand` (`L181`) | `15 / 45,697 B` | 1 (`L116` pre / `L116` post; edit @ byte `7350`) |
| `semidx-locate` | Replay only | `reconcile.integrate` (`L48`) | `9 / 241,004 B` | 8 (4 helper `fn`s + 4 `test` blocks) |
| `semidx-impact` | Replay only | `reconcile.checkExternalTargets` (`L255`) | `9 / 241,004 B` | 1 (`L52`) |
| `semidx-edit` | Replay only | `reconcile.declaresProvider` (`L279`) | `9 / 241,004 B` | 1 (`L266` pre / `L266` post; edit @ byte `11993`) |

Semantic-boundary probes (`cards.json#semantic_boundary_probes`):
`petclinic` constructor (`OwnerController.java:55`), `dubbo` constructor
(`DefaultMetricsReporterFactory.java:25`), and `hadoop` top-level `enum`
(`ResourceStatusType.java:25`).

All four `edits.json` records passed in-memory UTF-8 LF insertion and inverse
round-trip SHA-256 verification without modifying the disposable corpora.

### Existing Java Fixture And Test Inventory

- Fixture roots: `fixtures/vertical-slice/java/` (`Circle.java`, `Greeter.java`,
  `Shape.java`, `edits/`), `fixtures/repository-scale/`, `fixtures/call_path/`,
  and `fixtures/working_copy_sync/`.
- Test coverage in `tests/vertical_slice_test.zig`:
  - Entities/relationships/identity/edit-history: lines `60`, `134`, `271`,
    `297`, `320`, `356`, `515`, `684`, `807`, `842`, `887`, `911`, `958`, `996`,
    `1030`, `1052`.
  - Scoping, visibility, single-type/on-demand/static imports: lines `1310`,
    `1511`, `1559`, `1652`, `1716`, `1749`, `1804`, `1832`, `1851`, `1968`,
    `2010`, `2048`, `2084`, `2116`, `2156`, `2211`, `2239`, `4814`, `4895`,
    `5066`, `5087`, `5136`, `5184`.
  - Static calls, interfaces, hierarchy chains, value receivers, designators:
    lines `2396`, `2644`, `2766`, `2869`, `2985`, `3041`, `3066`, `3094`,
    `3131`, `3203`, `5274`, `5336`, `5402`, `5491`, `5542`, `5618`, `5701`,
    `5775`, `5831`, `5902`, `6070`, `6207`, `6330`, `6442`, `6481`, `6563`,
    `6596`.
- Note: `dubbo-impact` (`RandomLoadBalance extends AbstractLoadBalance`) is
  expected to exercise the closed/open supertype-chain check in real Dubbo
  source ([Follow-up 020](../followups/020_java_external_supertype_leaves_the_chain_open.md)).

## Stage 1: Build The Required Local Driver

Status: **completed** (2026-12-26).

Implemented the opt-in local Zig measurement driver (Zig `0.17.1`, no
`std.testing.io`, no production core/frontend/MCP changes, no default install
or ordinary-lane dependencies):

- `src/adoption/stdio.zig`: `BoundedChild` using `std.c.poll` to drain stdout
  and stderr simultaneously while running a `250 ms` macOS `proc_pidinfo`
  (`PROC_PIDTASKINFO`) child/driver RSS sampler even when stdout stays idle;
  streaming log files (`*_stdout.log`, `*_stderr.log`, `rss_samples.jsonl`)
  with a bounded reusable line buffer; `shutdown` deadline with `SIGKILL` +
  `waitpid` reap; and dual-era `McpClient` (`2026-07-28` and `2025-06-18`).
- `src/adoption/measure.zig`: relative-path escape checks, immutable server
  SHA-256 verification, non-disposable root guard, pre/post SHA-256 edit splice
  and inverse restore, exact nearest-rank quantile calculation
  (`ceil(p * n) - 1`), and `probe` / `replay` mode implementations.
- `src/adoption_measure.zig`: CLI entry point for
  `--manifest --roots --server --mode probe|replay|memory [--phase pilot|measured] --output`.
- `build.zig`: opt-in `adoption-measure` and `test-adoption-measure` steps
  (no `installArtifact`, not attached to `test-core`, `test`, `test-mcp`, or
  `preview-gate`).
- `tests/adoption_measure_test.zig`: 7 tests covering the macOS concurrent
  stdout/stderr + 250ms RSS idle-stdout deadline kill/reap probe, malformed
  JSON, unexpected EOF, late non-zero exit (`17`), missing RSS failure
  (`RssUnavailable`), bounded transcript retention over `2,000` streamed lines
  (`max_stdout_buf_len < 65,536`), root escape / edit hash / binary hash
  failures, pinned nearest-rank `p50`/`p95` (`n = 0, 1, 2, 10, 20, 30`), and
  real `fixtures/vertical-slice` replay over both MCP eras (`2026-07-28` and
  `2025-06-18`) including edit, `semidx_preflight_out_of_date` rejection, sync,
  and restore back to the original `source_state_id`.
- Updated `docs/agent-policy/tooling.md` (`Developer tools` table) and
  `MEMORY.md` (`Main commands` and `Active work`).

Verification results (immutable `<IMMUTABLE_SERVER_BIN>` SHA-256 verified
unchanged at `63b1ab8fa14f914c7da3368d20e2416eced9c5cf3870763571cd631b2a607b2e`):

| Command | Exit | Outcome |
| --- | --- | --- |
| `./scripts/check-zig-version.sh` | `0` | `Zig version 0.17.1 matches semidx target` |
| `zig fmt --check build.zig build.zig.zon src tests` | `0` | Passed |
| `zig build test-adoption-measure -Doptimize=ReleaseFast --summary all` | `0` | `12/12 steps succeeded; 7/7 tests passed` (`1s`, `MaxRSS: 19M`) |
| `zig build adoption-measure -Doptimize=ReleaseFast -- --help` | `0` | Printed CLI usage |
| `zig build test-core -Dgrammars-dir=/nonexistent -Dtree-sitter-prefix=/nonexistent --summary all` | `0` | `9/9 steps succeeded; 7/7 tests passed` (no driver dependency) |
| `zig build test -Doptimize=ReleaseFast --summary all` | `0` | `31/31 steps succeeded; 15/15 tests passed` (cached suites + launcher + smoke/call-path; driver tests excluded) |
| `zig build preview-gate -Doptimize=ReleaseFast --summary all` | `0` | `22/22 steps succeeded; 7/7 tests passed` (`dogfood` recovery over `158` units: `32` one-shot / `28` rebuilds, `32` sticky / `29` rebuilds) |

Next handoff: Stage 2 scripted `probe` and `replay` can run locally against
the frozen corpora via `<IMMUTABLE_DRIVER_BIN>`; the 24 paired agent sessions
and real-client probes stay **blocked** pending explicit transmission consent
and isolated runner profiles.

### Frozen Measurement Driver Before Stage 2/3 Runs (2026-12-27)

Before running any Stage 2 `probe`/`replay` or Stage 3 `memory` measurements,
the complete opt-in driver (including explicit `"detail":"compact"` in
`semidx_references`, fault-tolerant `probe`, canonical `replay` with per-op
stats and truncation tracking, and Stage 3 `memory` `--phase pilot|measured`)
was verified, committed, built with `-Doptimize=ReleaseFast`, and frozen:

| Item | Value |
| --- | --- |
| Driver commit | `9abac539e5fb56f3eeee27aa55f9fd14acfc30cc` (`9abac53`) |
| Immutable driver binary | `<IMMUTABLE_DRIVER_BIN>` (`ReleaseFast`, read-only `555`) |
| Driver binary SHA-256 | `3a019fa620fcef722d592fab04d5c5697ec3cc45537ea5f51b4ab66afaefe58f` |
| Measured server binary (`f99ce8b`) | `<IMMUTABLE_SERVER_BIN>` (`ReleaseFast`, read-only `555`, unchanged) |
| Server binary SHA-256 | `63b1ab8fa14f914c7da3368d20e2416eced9c5cf3870763571cd631b2a607b2e` |
| `zig fmt --check src/adoption/measure.zig` | Exit `0` |
| `zig build adoption-measure -Doptimize=ReleaseFast -- --help` | Exit `0` |
| `zig build test-adoption-measure -Doptimize=ReleaseFast --summary all` | Exit `0` (`12/12 steps succeeded; 9/9 tests passed`, `1s`, `MaxRSS: 19M`) |
| `zig build test-core -Dgrammars-dir=/nonexistent -Dtree-sitter-prefix=/nonexistent --summary all` | Exit `0` (`9/9 steps succeeded; 7/7 tests passed`) |

Freeze rule: do not modify or rebuild `<IMMUTABLE_DRIVER_BIN>` until all local
Stage 2 (`probe`, `replay`) and Stage 3 (`memory` pilot + measured) runs finish.

## Stage 2: Local Capacity Probe And Canonical Replay

Status: **local scripted `probe` and `replay` completed (`hadoop-edit` RSS cap reproduced); 24 paired agent sessions `blocked`** (2026-12-27).

Both runs used the frozen server `<IMMUTABLE_SERVER_BIN>` (`f99ce8b`, SHA-256
`63b1ab8fa14f914c7da3368d20e2416eced9c5cf3870763571cd631b2a607b2e`) and the
frozen driver `<IMMUTABLE_DRIVER_BIN>` (`9abac53`, SHA-256
`3a019fa620fcef722d592fab04d5c5697ec3cc45537ea5f51b4ab66afaefe58f`), protocol
era `2026-07-28`, `detail: "compact"`, `max_response_bytes: 32000`. Raw logs
stay local; sanitized JSON summaries are committed under
`docs/reports/017_adoption_baseline/`.

### Local Probe (`stage2_probe_summary.json`)

| Corpus | Classification | Censored | Units (total / current / pending) | `repo_map` seen / total (pages) | `analysis_failed` | Sync ms | Peak server RSS | RSS samples (missing) | Exit |
| --- | --- | --- | --- | --- | ---: | ---: | ---: | --- | ---: |
| `petclinic` | `complete` | `none` | `50 / 50 / 0` (`java: 50`) | `50 / 50` (`1`) | `0` | `43` | `32 KiB` | `1 (0)` | `0` |
| `dubbo` | `complete` | `none` | `4,050 / 4,050 / 0` (`java: 4,050`) | `4,050 / 4,050` (`5`) | `0` | `4,449` | `225.5 MiB` | `22 (0)` | `0` |
| `hadoop` | `complete` | `none` | `12,941 / 12,938 / 3` (`java: 12,624, ts: 313, py: 4`) | `12,941 / 12,941` (`13`) | `3` | `39,716` | `1,132.8 MiB` | `206 (0)` | `0` |
| `camel` | `measurement_censored` | `startup_timeout` | `n/a` | `0 / null` (`0`) | `n/a` | `180,008` | `777.0 MiB` | `718 (0)` | killed |
| `semidx` | `complete` | `none` | `154 / 151 / 3` (`zig: 104`, fixtures: `50`) | `154 / 154` (`1`) | `3` | `392` | `37.5 MiB` | `2 (0)` | `0` |

Notes:
- `camel` hit the `180 s` startup budget during initial `semidx_sync`; per Plan
  017 Stage 2, a time-cut probe stays inconclusive (`measurement_censored`) and
  does **not** confirm the `20,000`-unit diagnostic limit.
- `petclinic`, `dubbo`, `hadoop`, and `semidx` all reported `working_copy: in_sync`
  and complete `repo_map` pagination with `0` missing RSS samples.
- Graph totals: `petclinic` `212` defs / `2,122` assertions (`791` fact, `1,331`
  unresolved); `dubbo` `29,531` defs / `245,975` assertions (`108,812` fact,
  `137,163` unresolved); `hadoop` `124,942` defs / `1,343,912` assertions
  (`488,590` fact, `855,322` unresolved); `semidx` `2,799` defs / `23,691`
  assertions (`10,691` fact, `13,000` unresolved).

### Fresh-Process Startup Probes (`stage2_replay_summary.json`)

| Corpus | `n` | Failed | Startup-to-full-health `p50` | `p95` | Peak server RSS |
| --- | ---: | ---: | ---: | ---: | ---: |
| `petclinic` | `3` | `0` | `30.4 ms` | `35.4 ms` | `32 KiB` |
| `dubbo` | `3` | `0` | `4,260.2 ms` | `4,283.4 ms` | `219.0 MiB` |
| `hadoop` | `3` | `0` | `38,576.4 ms` | `40,006.2 ms` | `1,118.3 MiB` |
| `semidx` | `3` | `0` | `372.6 ms` | `388.7 ms` | `45.6 MiB` |

All four replay roots stayed below Stage 4 Rule 5's `60 s` startup threshold.

### Canonical 12-Card Replay (`stage2_replay_summary.json` + Repeat)

| Card | `n` | Failed | Censored | Seq `p50` | Seq `p95` | Peak server RSS | Edit ID / state OK | Truncated ops |
| --- | ---: | ---: | --- | ---: | ---: | ---: | --- | --- |
| `petclinic-locate` | `30` | `0` | `none` | `4.64 ms` | `5.40 ms` | `32 KiB` | — | `0` |
| `petclinic-impact` | `30` | `0` | `none` | `4.71 ms` | `5.03 ms` | `32 KiB` | — | `0` |
| `petclinic-edit` | `30` | `0` | `none` | `5.62 ms` | `6.91 ms` | `32 KiB` | `true / true` | `0` |
| `dubbo-locate` | `30` | `0` | `none` | `397.43 ms` | `401.63 ms` | `223.2 MiB` | — | `0` |
| `dubbo-impact` | `30` | `0` | `none` | `400.35 ms` | `429.39 ms` | `224.8 MiB` | — | `0` |
| `dubbo-edit` | `30` | `0` | `none` | `419.97 ms` | `457.00 ms` | **`1,785.0 MiB`** | `true / true` | `0` |
| `hadoop-locate` | `30` | `0` | `none` | `1,264.96 ms` | `1,318.17 ms` | `1,139.6 MiB` | — | `0` |
| `hadoop-impact` | `30` | `0` | `none` | `1,275.24 ms` | `1,281.37 ms` | `1,132.3 MiB` | — | `0` |
| `hadoop-edit` | `3` | `0` | **`server_rss_cap_exceeded`** | `1,415.72 ms` | `1,430.10 ms` | **`4,107.7 MiB`** | `true / true` | `context_after_edit: 3/3` |
| `hadoop-edit` (repeat) | `4` | `0` | **`server_rss_cap_exceeded`** | `1,423 ms` | `1,444 ms` | **`4,308.3 MiB`** | `true / true` | `context_after_edit: 4/4` |
| `semidx-locate` | `30` | `0` | `none` | `16.15 ms` | `16.44 ms` | `56.3 MiB` | — | `0` |
| `semidx-impact` | `30` | `0` | `none` | `16.43 ms` | `16.71 ms` | `56.3 MiB` | — | `0` |
| `semidx-edit` | `30` | `0` | `none` | `20.36 ms` | `20.79 ms` | `63.5 MiB` | `true / true` | `0` |

Key Stage 2 findings:
- **Reproduced product RSS-cap hit (Stage 4 Rule 2):** `hadoop-edit` exceeded
  the `4 GiB` (`4,294,967,296` B) server RSS ceiling `H` in both the main
  replay (`n=3` measured / `8` edit+restore cycles, peak `4,107.7 MiB`) and the
  confirmation repeat (`n=4` measured / `9` edit+restore cycles, peak
  `4,308.3 MiB`).
- **Repeated edit-cycle RSS growth on `dubbo-edit`:** both independent blocks
  grew from flat `~223 MiB` baseline (`dubbo-locate`/`dubbo-impact`) to
  `1,732.9 MiB` (peak `1,784.6 MiB`) and `1,733.3 MiB` (peak `1,785.0 MiB`)
  over `20` edit+restore cycles each (`~75 MiB` per edit+restore pair).
- **`semidx-edit`** grew modestly (`56.3 MiB` → `63.5 MiB`).
- **Preflight cost:** per-op `p50` is flat within each corpus regardless of
  query type (`dubbo` `~99–101 ms`, `hadoop` `~314–321 ms`, `semidx`
  `~4.0–4.3 ms`), with `semidx_sync_after_edit` `p50` at `119.0 ms` (`dubbo`)
  and `446.9 ms` (`hadoop`). All completed roots stayed below Rule 5's `1 s`
  read and `3 s` sequence/changed-sync budgets.
- **Edit identity and restoration:** all four edit cards preserved target
  entity IDs and restored baseline `source_state_id` (`true / true`); all
  disposable corpus working trees verified clean after replay.
- **Truncation:** `hadoop-edit` `semidx_context_after_edit` truncated on every
  measured call (`3/3` main, `4/4` repeat) at `max_response_bytes: 32000`.
- **Sampling note:** `petclinic` cards completed in `~0.3–0.5 s`, so the
  `250 ms` RSS sampler recorded `32 KiB` peak and `0` at initial spawn.

## Stage 3: Bounded Memory History Calibration Pilot (`dubbo`)

Status: **pilot completed (`pilot_churn` hit server RSS cap after `1/10` cycles; `pilot_control` completed `10/10`)** (2026-12-27).

Executed with the same frozen server `<IMMUTABLE_SERVER_BIN>` (`f99ce8b`, SHA-256
`63b1ab8fa14f914c7da3368d20e2416eced9c5cf3870763571cd631b2a607b2e`) and frozen
driver `<IMMUTABLE_DRIVER_BIN>` (`9abac53`, SHA-256
`3a019fa620fcef722d592fab04d5c5697ec3cc45537ea5f51b4ab66afaefe58f`). Committed
[`memory_calibration.json`](017_adoption_baseline/memory_calibration.json)
before starting the measured runs.

| Run | Status | Cycles | Baseline `B` | Effective cap `min(H, B + max(B, 512 MiB))` | End median RSS | Peak server RSS | Wall ms | States restored | Exit |
| --- | --- | --- | ---: | ---: | ---: | ---: | ---: | --- | ---: |
| `pilot_churn` | **`server_rss_cap_exceeded`** | `1 / 10` | `218.1 MiB` (`228,737,024` B) | `730.1 MiB` (`765,607,936` B) | `null` | **`799.9 MiB`** (`838,778,880` B) | `7,482` | `true` (cycle 1 + cleanup) | killed |
| `pilot_control` | `completed` | `10 / 10` | `218.9 MiB` (`229,556,224` B) | `730.9 MiB` (`766,427,136` B) | `220.6 MiB` (`231,358,464` B) | `220.6 MiB` | `12,961` | `true` | `0` |

Calibration formula inputs (`memory_calibration.json`):
- `max_cycle_sec = 0.696944` (from observed cycles before cap), `max_health_sec = 0.154471` → `c_sec = 0.698489`, `o_sec = 6.277325`, `derived_N = 1000`, `budget_status = "pilot_failed"`.
- Note: `c_sec` reflects only completed cycles (`pilot_churn` cycle 1 + 10 `pilot_control` cycles) because `pilot_churn` exceeded its baseline-relative RSS cap during cycle 2. The measured lane runs next against the committed `memory_calibration.json` without changing `derived_N` or the driver.
- Disposable `dubbo` working tree verified clean after pilot cleanup.

### Stage 3 Measured Lane (`stage3_memory_summary.json`)

Executed against the committed calibration
[`memory_calibration.json`](017_adoption_baseline/memory_calibration.json)
(SHA-256 `4653703479584bde60e5d1102d56cfe8631798a63d698427479b069da55d229c`, frozen `N = 1000`) with the exact same frozen
server `<IMMUTABLE_SERVER_BIN>` (`f99ce8b`, SHA-256 re-verified unchanged:
`63b1ab8fa14f914c7da3368d20e2416eced9c5cf3870763571cd631b2a607b2e`) and frozen
driver `<IMMUTABLE_DRIVER_BIN>` (`9abac53`, SHA-256 re-verified unchanged:
`3a019fa620fcef722d592fab04d5c5697ec3cc45537ea5f51b4ab66afaefe58f`).

| Run | Status | Cycles | Baseline `B` | Effective cap | End median RSS | Peak server RSS | Wall ms | States restored | Exit |
| --- | --- | --- | ---: | ---: | ---: | ---: | ---: | --- | ---: |
| `measured_churn_1` | **`server_rss_cap_exceeded`** | `1 / 1,000` | `218.6 MiB` (`229,261,312` B) | `730.6 MiB` (`766,132,224` B) | `null` | **`746.3 MiB`** (`782,565,376` B) | `6,721` | `true` | killed |
| `measured_churn_2` | **`server_rss_cap_exceeded`** | `1 / 1,000` | `218.2 MiB` (`228,851,712` B) | `730.2 MiB` (`765,722,624` B) | `null` | **`850.4 MiB`** (`891,748,352` B) | `7,107` | `true` | killed |
| `measured_control` | `completed` | `1,000 / 1,000` | `218.2 MiB` (`228,769,792` B) | `730.2 MiB` (`765,640,704` B) | `221.5 MiB` (`232,308,736` B) | `221.5 MiB` | `605,391` | `true` | `0` |
| `fresh_comparison` | `completed` | `0 / 0` | `218.2 MiB` (`228,802,560` B) | `730.2 MiB` | `218.2 MiB` | `218.2 MiB` | `5,730` | `true` (`source_state_id` matches) | `0` |

Stage 3 interpretation:
- **Reproduced product memory failure under churn (Stage 4 Rule 2):** Both
  independent churn runs (`measured_churn_1`, `measured_churn_2`) plus
  `pilot_churn` hit the baseline-relative cap `min(H, B + max(B, 512 MiB))`
  during cycle `2` (after only `1` completed 6-sync cycle), while
  `measured_control` completed all `1,000 / 1,000` unchanged 6-sync cycles
  (`6,000` syncs) in `10m 5s` with only **`+3.37 MiB`** total RSS growth
  (`228,769,792` → `232,308,736` B).
- **Combined with Stage 2 `hadoop-edit` (`4,107.7 MiB` and `4,308.3 MiB` cap
  hits after `8–9` edit+restore pairs) and `dubbo-edit` (`~223 MiB` → `1,785 MiB`
  over `20` edit+restore pairs):** repeated reconciliation on changed/churned
  roots drives steep RSS growth; unchanged syncs stay flat. This selects
  capacity/lifecycle memory investigation ahead of semantic expansion under
  Stage 4 Rule 2 (exact allocation attribution still needs a focused profile).
- Because both churn runs terminated at the RSS cap, the end-minus-baseline
  `excess_growth` comparison is `null` (`status: "incomplete"`,
  `allocation_study_triggered: false` on that numeric formula alone); the
  reproduced `server_rss_cap_exceeded` outcome itself is the Rule 2 trigger.
- Disposable `dubbo` working tree verified clean after all runs. No hosted
  agent sessions or real-client probes were executed (`blocked`).

## Follow-Up: Where The Memory Went

Status: **cause found and corrected; both edit cards and the memory lane
repeated on the corrected server, all complete** (2026-12-27, backlog item 11).

The Stage 2 and Stage 3 records above stand. An independent check recomputed
the 12 card timings and peaks from the raw records and they agree. It adds what
the resident size alone could not show.

**The growth is bounded on `dubbo`.** At the end of each `dubbo-edit` cycle
the resident size rises by about 103 MiB for the first 15 edit+restore pairs
and then stays at about 1,733 MiB. The `~75 MiB` per pair given in Stage 2 is
the average over both phases.

**Live data does not grow.** The measured `f99ce8b` server ran on private
copies of the corpora while `footprint` and `vmmap -summary` read its memory:

| Corpus | Changed syncs | Live allocations | Process footprint | Freed blocks still mapped (`Malloc Large (empty)`) |
| --- | ---: | --- | --- | --- |
| `dubbo` | `450` (fresh names) | `197.6` → `198.7 MB` | `217 MB` → `1.4 GB`, peak `1.7 GB` | `17 MB` → `1.2 GB` |
| `hadoop` | `10` (edit+restore) | `1.0` → `1.0 GB` | `1.1` → `3.9 GB` | `106 MB` → `1.9 GB` resident + `1.0 GB` swapped |

So this is neither a leak nor retained history. Each changed sync builds a new
snapshot from arrays of many megabytes and frees the previous one; the C
allocator of macOS keeps the freed blocks mapped and charges them to the
process. Whether the growth on `hadoop` is bounded was not measured.

**Variants, one mechanism at a time** (`dubbo`, 20 edit+restore pairs, same
build):

| Variant | Footprint after the run | Peak | Changed sync, median |
| --- | ---: | ---: | ---: |
| C allocator (as before) | `1,725 MB` | `1,777 MB` | `128 ms` |
| `malloc_zone_pressure_relief` after each sync | `1,726 MB` | `1,778 MB` | `128 ms` |
| Blocks from 128 KiB mapped directly, smaller ones as before | `193 MB` | `279 MB` | `136 ms` |
| `std.heap.smp_allocator` | `226 MB` | `312 MB` | `136 ms` |

On `hadoop` (10 pairs, both run at the same time) the last two stayed at
`970 MB` and `1,056 MB`. The server now uses `std.heap.smp_allocator` on macOS
([`server_allocator.zig`](../../src/mcp/server_allocator.zig)): it needs no
allocator code of our own, for about 30 MB more on `dubbo`. Other platforms
keep the C allocator, since nothing was measured there.

**Repeat on the corrected server.** Server of `20f6a5c` (SHA-256
`48b6a5e01ca89789726f45ba41f305df61c84f6214718f7d2aa8423caac5c6ca`), the same
frozen driver, cards, edits and corpora; records in
[`memory_fix_20f6a5c/`](017_adoption_baseline/memory_fix_20f6a5c/manifest.json).

| Card | `n` | Censored | Seq `p50` (before) | Seq `p95` (before) | Peak server RSS (before) |
| --- | ---: | --- | ---: | ---: | ---: |
| `dubbo-edit` | `30` | `none` | `438 ms` (`420`) | `449 ms` (`457`) | `299.8 MiB` (`1,785.0`) |
| `hadoop-edit` | `30` | `none` | `1,472 ms` (`1,416`, `n=3`) | `1,609 ms` (`1,430`, `n=3`) | `1,528.8 MiB` (cap hit at `4,107.7`) |

| Run (`N = 1000`) | Cycles | Baseline | End median RSS | Peak server RSS | Growth beyond control |
| --- | ---: | ---: | ---: | ---: | ---: |
| `measured_churn_1` | `1,000 / 1,000` | `217.5 MiB` | `247.4 MiB` | `331.8 MiB` | `29.6 MiB` |
| `measured_churn_2` | `1,000 / 1,000` | `217.5 MiB` | `247.4 MiB` | `327.6 MiB` | `29.6 MiB` |
| `measured_control` | `1,000 / 1,000` | `217.6 MiB` | `217.9 MiB` | `236.5 MiB` | n/a |

Both churn runs stay below the `128 MiB` threshold of Stage 3, so the
allocation-study trigger is not met. The remaining 29.6 MiB came over 6,000
changed syncs with fresh names; what it consists of was not examined. The result
holds for `dubbo`, macOS and 1,000 cycles. The cards without edits were not
repeated.

**What this means for published binaries.** The plan measures `ReleaseFast`, but
`scripts/package-release.sh` builds `ReleaseSafe`, where Zig gives the server its
checking allocator instead of the C allocator. The installed `0.2.0` therefore
never had this growth: 20 edit+restore pairs on `dubbo` left it at `332 MB` (start
`331`, peak `436`), 5 pairs on `hadoop` at `1,491 MB` (start `1,491`, peak
`2,083`). Timings and memory of this plan describe a development build; a changed
sync of `dubbo` takes `146 ms` in `0.2.0` against `128 ms`.

**Linux** (backlog item 18; arm64 VM, static musl builds, parts of Dubbo because
the VM had 260 MB free; `URL.java`, which many units depend on, edited and
restored):

| Build | Units | Changed syncs | Resident size |
| --- | ---: | ---: | --- |
| `ReleaseSafe`, as published | `882` | `200` | `106` → `133 MB`, peak `155 MB` |
| `ReleaseFast` | `1,170` | `200` | `63` → `91 MB`, peak `119 MB` |

Linux does not keep freed snapshots. What remains is about `0.14 MB` per changed
sync, and macOS shows the same with both builds (`+56` and `+57 MB` after 400
changed syncs, `1,170` units), so it is data of the graph, not of the allocator
(backlog item 24). x86-64 and full `dubbo` were not run on Linux.

**Corrections to the record above**

- A first probe with the driver of `4751f2b` ran at 13:19 and was cut off at
  `camel`; the Stage 2 table shows the second probe. `camel` was therefore
  probed twice, not once as planned. In the first probe the host was short of
  memory; in the second the server held `684` to `777 MiB` until the `180 s`
  limit.
- The sanitized `runs.jsonl` that the plan asks for is not committed yet.
