---
title: "Clojure development tools and optional packages"
doc_type: "plan"
lifecycle: "active"
status: "planned"
agent_action: "reference_for_context"
updated: "2026-12-06"
---

# 035 Clojure Development Tools And Optional Packages

An agent with one `semidx-mcp` connection can find a Clojure definition,
inspect the project's REPL, load an edited file, run one test, and clean up the
session. A developer can use the same connection from an MCP client or inspect
setup and prerequisites in CLI help. The release includes an offline-installable
Clojure/JVM runtime package and a separate lint and format package.

[Proposed ADR 029](../adr/029_clojure_tools_with_optional_local_packages.md) owns
the architectural decision. Create the [progress log](../reports/035_clojure_development_tools_and_optional_packages_progress.md)
when execution begins. This plan can proceed independently of
[Plan 034](034_cross_file_call_paths_for_all_preview_languages.md), which owns
qualification of static call paths. The first implementation prerequisite is
acceptance of ADR 029. While it is proposed, review and refine the documents.
Resume execution at Stage 0 after acceptance is recorded.

## Scope And Boundaries

[Plan 036](036_on_demand_language_analyzer_packages.md) owns language analyzer
discovery and activation and the shared package manifest and installer. Stages
0 through 2 below can proceed independently after ADR 029 is accepted. Stage 3
uses the installer and the runtime and tools package roles from Plan 036 Stage 2.

| Owner | Responsibility and dependency direction |
| --- | --- |
| `src/mcp/main.zig`, `root.zig`, `tools.zig` | Register schemas, describe effective availability, enforce the operator's per-root execution opt-in and route Clojure requests. Graph tools retain their existing snapshot workflow. |
| Clojure tools beside `src/mcp/` | Check project and session identity, serialize evaluations within a session, track process ownership and convert transport results to typed tool results. |
| Local nREPL adapter | Implement the subset of bencode and nREPL required by the tools. Manage message IDs, bounded streaming replies and deadlines. Keep the adapter independent of graph types, the CLI and package installation. |
| Launcher and optional packages | Supply the selected JVM, prepared classpath, and local executables. Expose a small versioned package manifest used by the capability check and launcher. Package installation runs outside the MCP server. |

The first slice targets Clojure/JVM. Managed launch supports `deps.edn`
projects with explicitly selected aliases and a prepared local classpath.
Projects using another build system can use an existing compatible nREPL.
Managed Leiningen launch, ClojureScript, structural editing, a general plugin
loader, automatic downloads, and use of runtime observations as graph facts
are outside this plan. The preview tool names below are working names. Fix
the names and field shapes in Stage 0 before implementation.

## User And Agent Contract

| Proposed tool | User-visible behavior |
| --- | --- |
| `semidx_clojure_status` | Report feature state, configured root, approved endpoint hints, installed package versions, supported operations, and known remedies. The call itself starts no process, sends no code and downloads nothing. |
| `semidx_clojure_repl_open` | Inspect configured candidates and the root's `.nrepl-port` as a hint. Attach to a verified, approved local REPL or start an isolated one when `start_if_missing` is explicitly set and a compatible prepared profile is available. Return a session ID, `attached` or `owned`, and the observed root, runtime and classpath evidence. |
| `semidx_clojure_repl_close` | Close the session allocated by semidx. Stop and reap the JVM only if semidx launched it. Repeated close leaves the same outcome for the same session ID. |
| `semidx_clojure_eval`, `semidx_clojure_load_file` | Evaluate in the selected namespace or load one root-relative file. Return session and source evidence, value, stdout, stderr, and timeout or evaluation status. Loading reports the exact bytes used by digest. |
| `semidx_clojure_test`, `semidx_clojure_inspect` | Run one `clojure.test` Var or a selected namespace. Inspect a Var, its source metadata and namespace alias, or expand one macro step in the selected session. |
| `semidx_clojure_lint`, `semidx_clojure_format` | Use the selected project's local configuration and return lint locations or formatting edits. The format tool returns a preview and the client applies the edits in its normal editing workflow. |

Publish the schemas in `tools/list` even when execution is disabled and route
clients to `semidx_clojure_status` for effective availability. Status exposes
prerequisites and reasons such as `disabled`, `runtime_missing`,
`dependencies_unprepared`, `project_mismatch`, `identity_unverified`,
`endpoint_approval_required`, and `unsupported_operation`. `--help` and the
MCP reference name the enablement flag, local package lookup, installation
and dependency-preparation steps. A profile records the canonical worktree,
ordered classpath, alias selection, selected JVM, and preparation inputs.
Missing entries or changes to preparation inputs require preparation again.
Status distinguishes verified source origins from verified loaded bytes.
An ordinary nREPL can report a resource
path without proving the exact bytes already compiled. In that case report
the loaded revision as unknown and require explicit file load or owned REPL
before a verification command can claim current code. Track byte evidence
only for explicit loads, and invalidate that claim when session state can have
changed. An edit to a graph source still requires `semidx_sync` for graph reads.

Project candidates are local and bounded to configured endpoints and the root
hint. TCP attachment requires explicit endpoint approval. Reuse requires a
matching canonical worktree and compatible ordered classpath for the relevant
profile, with namespace origins checked before using loaded project code. When
compatibility cannot be established, report the reason and allow a managed
session on explicit request. Attached sessions share JVM state. Process cleanup
closes only the allocated nREPL session there. Owned launches use a private
local endpoint, serialize startup for the same root/profile, and clean up on
normal exit, startup failure, and MCP disconnect. A timeout sends `interrupt`
when supported and reports when evaluation may still be running. Bound request
size, output, sessions and deadlines. Keep child logs off MCP stdout, and keep
raw REPL forms, output, credentials and environment out of diagnostic logging.

## Stages

### Stage 0 — Contract And Runtime Probes

Record a Stage 0 contract and fixture instructions in the progress log and
its evidence directory. Use [the protocol](https://spec.nrepl.org/) and
[the upstream server reference](https://nrepl.org/nrepl/usage/server.html) to
pin the test versions and run probes for `describe`, session clone and close,
`eval`, `load-file`, and `interrupt`. Probe two worktrees with the same
namespaces but different definitions, then edit a file while its earlier definition is
loaded. Record which identity checks are available in standard nREPL, how the
launcher will establish the managed session identity, how limits are enforced,
and what status appears when any evidence is insufficient. Freeze the argument
and response examples, including base-only and disabled discovery, before
Stage 1. If a required operation lacks the proposed evidence, narrow the
applicable case and add the unsupported case to the contract before proceeding.

### Stage 1 — Attach To An Existing REPL

Add the nREPL client, MCP status, attach, close, eval and file load. Exercise
the regular stdio entry point against a pinned JVM started outside semidx.
Prove reuse, namespace continuity, explicit reload and detachment. Verify
that a foreign worktree, classpath mismatch or stale port cannot receive a
mutating operation and that graph tools remain available when the runtime
capability is disabled, unavailable or timed out. Add the focused transport
tests to `zig build test-mcp` without a JVM prerequisite for that lane.

### Stage 2 — Owned REPL And Clojure Verification

Implement managed launch from a prepared profile with an explicitly selected
local runtime. Use a private local endpoint and a bounded startup handshake.
Run the discovery and reuse check before launch. Serialize concurrent requests
within one server, and use a per-worktree/profile lock and validated process
record to prevent duplicate managed JVMs across cooperating MCP processes.
Use a per-client session and give the launching process ownership. A second
client detaches, and discovery reports a stopped session if its owner exits.
Use an owner-liveness channel so the managed JVM also exits after abrupt owner
loss. A port file or a stale PID alone supplies insufficient ownership evidence.
Add test-by-Var and test-by-namespace, Var inspection and single-step
macro expansion. Add `zig build test-clojure-tools` as an explicit live lane
with a documented prerequisite command and a failing diagnostic when its
declared runtime inputs are absent.

### Stage 3 — Optional Distributions

Use opt-in local archives for the first release, with macOS arm64 as the first
verified package target. The runtime archive contains a pinned JRE, bootstrap
Clojure and dependencies, pinned nREPL, and a pinned Clojure CLI for classpath
preparation. The bootstrap profile can run a source-only fixture offline on a
host without Java or Clojure installed. For a project with its own dependencies,
an explicit preparation command materializes the selected `deps.edn` classpath
using the project's configured versions and aliases. Dependency fetching is
consented to in that command, when needed. MCP launch reads the prepared local
profile and never runs a resolver. If the project needs a different JVM or an
unsupported launcher configuration, report that requirement and offer attach.
[Clojure CLI](https://clojure.org/reference/clojure_cli)

Add a separate archive for pinned standalone `clj-kondo` and `cljfmt`. Run them
with the project configuration and bound their output. Check the runtime-only,
tools-only and combined installations through their actual commands. Use the
manifest schema and install and list commands from Plan 036. Add explicit local
removal for the runtime and tools roles. Apply the shared artifact validation and
record the Clojure components, licenses and notices. Keep upstream dependency
fetching in an explicit packaging preparation step. Release evidence includes
an offline install and launch from a fresh user directory with an empty system
Java/Clojure environment and a separate prepared project with a dependency.
[clj-kondo](https://github.com/clj-kondo/clj-kondo) ·
[cljfmt](https://github.com/weavejester/cljfmt)

### Stage 4 — Acceptance And Documentation

Run the same stdio workflow with a matched existing REPL and a managed JVM.
Start with only `tools/list` and the status tool. Find one graph definition,
load a changed file, observe the change, run one test, and close. Include a
failed startup, a non-matching worktree, and a clean base installation without
either archive. Compare graph answers with and without the capability enabled
on the same indexed bytes. Update the MCP reference, release notes, and
`MEMORY.md` to match verified availability. At release, link the installation
and command discovery path from the README. Keep the static capability matrix
about frontend facts and link to the REPL reference from its Clojure section.
Use the plan and progress log status checks at closure.

## Verification Matrix

| Guarantee | Lowest sufficient proof | Negative or boundary case |
| --- | --- | --- |
| Protocol and bounded output | Unit tests for fragmented bencode, matching IDs and result budgets | Malformed, oversized, interleaved, disconnected and timed-out replies |
| Explicit discovery and execution consent | stdio schema and calls in base, disabled, attached, managed and package configurations | Unknown fields, disabled call, missing runtime, incompatible manifest, unsupported operation |
| Reuse of the right REPL | Live sibling worktrees with distinct return values and a shared namespace name | Stale port, same root with different classpath, unverified session, foreign endpoint |
| Loaded-code evidence | Same-session old value, explicit file load, new value, focused test | Edit of a loaded file and later evaluation that invalidates prior evidence |
| Ownership and cleanup | Live startup and close tests with process liveness checks | Concurrent opens across two servers, owner failure, attach and detach, timeout, startup failure, and MCP EOF |
| Independent and usable packages | Fresh-user release smoke for the base binary, each package alone and both together | Bad integrity, unsupported platform, partial install, missing project deps and upgrade failure |
| Graph independence and clean stdout | `zig build test-mcp`, `zig build preview-gate` and snapshot comparison | Missing packages, failed REPL operations and edited sources requiring ordinary sync |

Before Zig changes, run `./scripts/check-zig-version.sh`. Finish with `zig fmt
--check build.zig src tests`, `zig build test-core`, `zig build test`, `zig
build test-mcp`, `zig build test-clojure-tools`, and `zig build preview-gate`.
Record the exact commands, runtime versions, package checksums, dependency
profile, cleanup outcomes, and any unavailable platform in the progress log.
Acceptance requires the complete edit-and-test loop from MCP discovery through
cleanup and an offline package install demonstrated on the documented target.
Package creation or release verification that lacks its required platform or
local inputs is recorded as blocked at that stage. Resume by running the
missing proof. Tagged package release follows the repository's release process.
