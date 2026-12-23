---
title: "Launcher and client setup run a stale developer build and wrong root outside semidx"
doc_type: "follow_up"
lifecycle: "completed"
status: "fixed"
agent_action: "historical_reference_only"
updated: "2026-12-23"
---

# Launcher And Client Setup Run A Stale Developer Build And Wrong Root Outside semidx

## Classification

`bug`

## Source

Live MCP verification from a separate Elixir and TypeScript application
repository on 2026-12-22, after `5cab7b9` (*Run the released semidx-mcp for
agents with --installed*) and [Plan 041](../plans/041_linux_distribution.md)
(`0.2.0` installed through Homebrew at `/opt/homebrew/bin/semidx-mcp`).

## Current Behavior

While Homebrew `semidx` `0.2.0` is installed (`/opt/homebrew/bin/semidx-mcp --version`
prints `semidx-mcp 0.2.0`), calling `semidx_health` with `{"detail": "full"}`
from an Antigravity session opened on another repository (`<app-repo>`) answered
from a child process running:

```text
<semidx-checkout>/zig-out/bin/semidx-mcp --root <semidx-checkout>
```

That binary was an un-rebuilt local developer artifact left over in
`zig-out/bin/semidx-mcp` from before the `0.1.0` and `0.2.0` version bumps (it
already carried `frontend.typescript` `plan-039+ts-abi15` and `frontend.zig`
`plan-038+ts-abi15`, still reported `0.1.0-preview.5`, and lacked `0.2.0`'s
`updates` field).

Smallest response slice from `semidx_health({"detail": "full"})`:

```json
{
  "product_version": "0.1.0-preview.5",
  "server": {
    "name": "semidx",
    "title": "semidx local MCP preview",
    "version": "0.1.0-preview.5"
  },
  "root": "<semidx-checkout>",
  "working_copy": {
    "status": "in_sync"
  }
}
```

Expected vs. actual:

- **Expected binary:** `/opt/homebrew/bin/semidx-mcp` (`product_version: "0.2.0"`).
  Outside the `semidx` repository, `semidx` must always come from the installed
  Homebrew release; the developer build (`zig-out/bin/semidx-mcp`) may be used
  only when explicitly working on the `semidx` project itself.
- **Actual binary:** `<semidx-checkout>/zig-out/bin/semidx-mcp`
  (`product_version: "0.1.0-preview.5"`).
- **Expected root:** `<app-repo>` (or an explicit refusal when the server's
  configured root does not match the active repository).
- **Actual root:** `<semidx-checkout>`, reported with
  `working_copy.status: "in_sync"`.

Three defects combined to produce this state:

1. **Inverted default in [`scripts/semidx-mcp.sh`](../../scripts/semidx-mcp.sh).**
   Without `--installed`, the launcher still defaults to
   `<semidx-checkout>/zig-out/bin/semidx-mcp`. Any MCP configuration or example
   that omits `--installed` — including the JSON example still in
   [`docs/mcp/local_preview.md`](../mcp/local_preview.md#configure-a-local-client)
   and existing global agent configs/skills — silently runs whatever stale
   binary remains in `zig-out/bin/semidx-mcp`, even when Homebrew `0.2.0` is
   installed and the session targets another repository.
2. **No target-repository guard on the developer build.**
   The launcher allows `<semidx-checkout>/zig-out/bin/semidx-mcp` to run
   implicitly without an explicit developer opt-in and regardless of whether
   the target repository is `<semidx-checkout>` itself. Nor does a stale
   `zig-out` build warn when its compiled version lags behind
   [`build.zig.zon`](../../build.zig.zon).
3. **Antigravity MCP configuration path mismatch and global `--root` pinning.**
   Antigravity loads global MCP servers from `~/.gemini/config/mcp_config.json`
   (and plugin `mcp_config.json` files). Earlier setup updated
   `~/.gemini/antigravity/mcp_config.json` with `"args": ["--installed"]`, while
   the active `~/.gemini/config/mcp_config.json` kept
   `scripts/semidx-mcp.sh --root <semidx-checkout>` without `--installed`. In
   addition, both [`README.md`](../../README.md#connect-any-mcp-client) and
   [`docs/mcp/local_preview.md`](../mcp/local_preview.md#configure-a-local-client)
   direct Antigravity users to a per-project `.agents/mcp_config.json`, which is
   not a documented Antigravity MCP config location, while a single global
   `semidx` entry pinned to `--root <semidx-checkout>` silently serves the
   `semidx` repository graph in every other workspace.

## Why Deferred

Observed during a read-only verification check from another workspace. Fixing it
cleanly changes [`scripts/semidx-mcp.sh`](../../scripts/semidx-mcp.sh) CLI
defaults, [`docs/mcp/local_preview.md`](../mcp/local_preview.md),
[`README.md`](../../README.md), and [`docs/agent-policy/tooling.md`](../agent-policy/tooling.md#which-semidx-mcp-agents-run)
together and needs dedicated launcher tests.

## Acceptance Direction

- Make the installed release binary (Homebrew prefix / `PATH`, rejecting
  `<semidx-checkout>/zig-out/*`) the default in
  [`scripts/semidx-mcp.sh`](../../scripts/semidx-mcp.sh), and fail closed with
  exit status 1 when no release is installed rather than falling back to
  `zig-out`. Keep `--installed` accepted as a compatibility no-op.
- Require an explicit developer flag (such as `--dev`) to run
  `<semidx-checkout>/zig-out/bin/semidx-mcp`, intended only for `semidx`
  development (for example as `semidx-dev`), and reject `--dev` when the
  resolved `--root` is outside `<semidx-checkout>` unless an explicit
  fixture/dogfood override is passed.
- Check and correct the Antigravity configuration guidance in
  [`README.md`](../../README.md#connect-any-mcp-client),
  [`docs/mcp/local_preview.md`](../mcp/local_preview.md#configure-a-local-client),
  and [`docs/agent-policy/tooling.md`](../agent-policy/tooling.md#which-semidx-mcp-agents-run):
  name `~/.gemini/config/mcp_config.json` accurately, remove or verify the
  `.agents/mcp_config.json` claim against actual client behavior, and ensure a
  global server entry cannot silently answer queries for `<app-repo>` from
  `<semidx-checkout>`.

## Required Tests

- Launcher test: running `scripts/semidx-mcp.sh` with no `--installed` flag
  selects the installed release binary (including Homebrew's default prefix when
  `PATH` omits it), rejects `zig-out/bin` on `PATH`, and exits 1 when no release
  binary is installed even if `zig-out/bin/semidx-mcp` is present.
- Compatibility test: `scripts/semidx-mcp.sh --installed` still succeeds and
  selects the same installed release binary.
- Developer-mode boundary test: `scripts/semidx-mcp.sh --dev` runs
  `zig-out/bin/semidx-mcp` when `--root` resolves to `<semidx-checkout>`, and
  exits non-zero with a clear message when `--root` points at an external
  repository (unless an explicit test/fixture override is provided).
- Documentation check: every client snippet in `README.md` and
  `docs/mcp/local_preview.md` uses the installed release by default and names
  only verified per-client MCP configuration paths.

## Resolution

Fixed on 2026-12-23 on `dev`:

- [`scripts/semidx-mcp.sh`](../../scripts/semidx-mcp.sh) now selects the
  installed `semidx-mcp` release by default (searching `PATH` and Homebrew's
  default prefixes, rejecting `<semidx-checkout>/zig-out/*` and symlinks into
  `zig-out`, and exiting 1 when no release is installed rather than falling
  back to `zig-out`). `--installed` remains accepted as a compatibility alias.
- [`scripts/semidx-mcp.sh`](../../scripts/semidx-mcp.sh) accepts `--dev` to run
  `<semidx-checkout>/zig-out/bin/semidx-mcp` only when the resolved target root
  (from `--root`, `SEMIDX_ROOT`, Git top-level, or working directory) equals
  `<semidx-checkout>` itself; external roots and `--dev --installed` exit 2.
- [`README.md`](../../README.md),
  [`docs/mcp/local_preview.md`](../mcp/local_preview.md),
  [`docs/agent-policy/tooling.md`](../agent-policy/tooling.md#which-semidx-mcp-agents-run),
  [`scripts/package-release.sh`](../../scripts/package-release.sh), and
  [`.mcp.json`](../../.mcp.json) now register Antigravity globally without
  `--root "$PWD"` (`agy mcp add semidx "$(command -v semidx-mcp)"`), explaining
  that `agy mcp add` writes to `~/.gemini/config/mcp_config.json` across all
  projects (where Antigravity spawns `stdio` servers in the active workspace)
  while workspace-specific options belong in `<workspace>/.agents/mcp_config.json`.

Verification:

| Requirement | Evidence | Outcome |
| --- | --- | --- |
| Default selects installed release, Homebrew prefix fallback, fail-closed without release, and `zig-out` rejection on `PATH` | [`tests/mcp_launcher_test.zig`](../../tests/mcp_launcher_test.zig) (`zig build test-core -Dgrammars-dir=/nonexistent -Dtree-sitter-prefix=/nonexistent`) | 7/7 launcher tests pass |
| `--installed` and compatibility aliases (`mcp-stdio.sh`, `start-mcp-server.sh`) | `semidx-mcp.sh keeps --installed and compatibility aliases working` ([`tests/mcp_launcher_test.zig`](../../tests/mcp_launcher_test.zig)) | Pass |
| `--dev` runs `zig-out/bin/semidx-mcp` only for `<semidx-checkout>` and rejects external roots and invalid flag combinations | `semidx-mcp.sh --dev runs zig-out only for the semidx checkout itself` and `semidx-mcp.sh --dev refuses external repositories and invalid option combinations` ([`tests/mcp_launcher_test.zig`](../../tests/mcp_launcher_test.zig)) | Pass |
| End-to-end JSON-RPC stdio `semidx_health` through `scripts/semidx-mcp.sh` (default installed and `--dev`) | `semidx-mcp.sh serves MCP over stdio from an installed binary by default and from zig-out with --dev` ([`tests/mcp_smoke_test.zig`](../../tests/mcp_smoke_test.zig); `zig build test-mcp` and `zig build test`) | 22/22 `test-mcp` tests and 31/31 `test` steps pass |
| Live `semidx_health` from an external Elixir/TypeScript repository with `scripts/semidx-mcp.sh` registered without `--root` | `semidx_health({"detail": "compact"})` over stdio from the external workspace | `product_version: "0.2.0"`, `updates.running_binary.path: "/opt/homebrew/bin/semidx-mcp"`, `root` resolved to the external repository (164 units: 93 Elixir, 71 TypeScript) |
