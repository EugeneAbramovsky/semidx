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
