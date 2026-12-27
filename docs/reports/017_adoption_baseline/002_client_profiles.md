---
title: "Plan 017 client profiles and isolation status"
doc_type: "reference"
lifecycle: "active"
status: "active"
agent_action: "reference_for_context"
updated: "2026-12-26"
---

# 002: Client Profiles And Isolation Status

Companion artifact for
[Plan 017](../../plans/017_adoption_baseline_and_priority_selection.md).
Records installed client versions, launch placeholders, and the current
readiness state for real-client and paired-agent lanes.

## Installed Clients (Presence Only)

| Client | Observed version | Role | Readiness |
| --- | --- | --- | --- |
| Claude Code (`claude`) | `2.1.332` | Default paired client and Stage 3 real client #1 | **blocked** |
| Codex CLI (`codex`) | `0.179.0` | Stage 3 real client #2 | **blocked** |
| Local stdio control (`semidx` driver) | Planned in Stage 1 | Replay, memory, and transport control | **planned** |

Binary presence confirms executables exist on the host; it does not establish
authentication, model visibility, disposable-profile isolation, or egress
denial.

## Required Launch Placeholders

All timed replay and agent sessions must invoke the immutable `ReleaseFast`
binary directly rather than `scripts/semidx-mcp.sh`:

```text
<IMMUTABLE_SERVER_BIN> --root <LOCAL_ROOTS_JSON>:<corpus_id>
```

Expected binary SHA-256 (from [`manifest.json`](manifest.json)):
`63b1ab8fa14f914c7da3368d20e2416eced9c5cf3870763571cd631b2a607b2e` (built from
commit `f99ce8b42aa79b380a2c0348881f7f29647260dd`, Zig `0.17.1`, `ReleaseFast`).

## Blocked Prerequisites (Hosted Agent And Real-Client Lanes)

The 24 paired agent sessions (Stage 2) and both real-client Stage 3 probes
(`claude`, `codex`) remain **blocked** until all of the following are recorded:

1. **Explicit transmission consent reference** naming provider/destination,
   model id (and reasoning effort / settings), corpora (`petclinic`, `dubbo`,
   and the synthetic `Probe.java` recovery fixture), and allowed data classes
   (source excerpts from manual reads, graph values, and prompts/tool results).
2. **Disposable isolated client profiles** under a dedicated evaluation account
   or isolated runner (without modifying global settings or redefining
   `HOME`/`CODEX_HOME` in the active session), proving no inherited `semidx`
   mandates, blocking hooks, web/network tools, or cross-session memory load.
3. **Egress-denial probe** confirming tool sandboxing blocks outbound network
   connections (including shell children if shell is exposed) against a
   runner-owned endpoint using a fixed non-source payload.
4. **Untimed disposable preflight probes** for both manual (no `semidx` tool)
   and assisted (`semidx_sync` and `semidx_context` succeed) variants, with
   sanitized tool/instruction inventories and config hashes archived here.
