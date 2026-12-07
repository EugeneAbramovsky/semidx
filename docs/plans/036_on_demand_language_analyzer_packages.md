---
title: "On-demand language analyzer packages"
doc_type: "plan"
lifecycle: "active"
status: "planned"
agent_action: "reference_for_context"
updated: "2026-12-06"
---

# 036 On-Demand Language Analyzer Packages

Install one semidx MCP server, discover the languages in a working copy, and
offer the analyzers that are missing. After the operator approves installation,
activate the installed analyzer and publish its results on sync. Repeat that
flow when the project adds files in a language from the catalog. The first
release proof uses a project that starts with Java and later adds Clojure. It
finds a Clojure definition and a cross-file call path after installation, within
the same stdio connection.

Execution starts at Stage 0 after [ADR 030](../adr/030_on_demand_language_packages.md)
is accepted. Create the [progress log](../reports/036_on_demand_language_analyzer_packages_progress.md)
at that point. [Plan 035](035_clojure_development_tools_and_optional_packages.md)
owns REPL and development tools. Its work on attaching to a REPL and running
commands can proceed independently. Use the shared manifest and installer from
Stage 2 of this plan when distributing those optional archives.

## Scope And Interfaces

| Boundary | Responsibility |
| --- | --- |
| Source discovery and language catalog | Recognize paths using the existing scan policy and extension rules. List catalog languages, source counts, and package candidates independently of analyzer activation. Use the shipped catalog and approved local release metadata. |
| Package installer | Verify the release manifest and archive, select a compatible first-party artifact, and install it into an operator-controlled directory. Use a staging directory and atomic activation of the installed version. The installer can run outside MCP. |
| Frontend coordinator and local worker | Select the bundled or packaged frontend for a language. Start the packaged worker at first use. Exchange bounded analysis inputs and batches using a release-pinned private protocol. Keep the host's context and dependency tracking. |
| Index and publication | Reconcile source and analyzer changes through existing unit identity, validation, dependencies and publication. Distinguish source identity from the active analysis configuration. |
| MCP and CLI | Show installed, active, missing and incompatible packages, what they provide, and the next action. Expose consent and install results without coupling discovery to outbound access. |

The first target is macOS arm64. Keep the full build and provide a second
distribution with packaged Clojure and the other six analyzers bundled. Use a
first-party catalog, a release-pinned host and worker, and manually verified
release artifacts. A new language package is selectable when the host release
recognizes that language and has a matching catalog entry. General third-party
plugins, automatic upgrades, hot removal, file watching, migration of the
other bundled analyzers, and Clojure REPL integration are outside this plan.

## Observable Behavior

1. **Discover locally.** The initial scan and `semidx_sync` count recognized
   source files even when a corresponding package is missing. `semidx_health`
   and a dedicated package status tool expose detected language, active
   analyzer, installed versions, eligibility, and remedy. The status is also
   available in CLI help and `semidx-mcp packages status`. A known language
   with no compatible artifact reports that condition. Unrecognized suffixes
   follow the existing scan policy. Source discovery and normal graph queries
   perform no package retrieval and launch no installer.
2. **Offer the install.** `semidx_sync` returns structured offers, including
   package, role, version, platform and next action. The agent can invoke an
   explicitly advertised install tool for the offer. When the MCP client
   supports the negotiated form elicitation flow, the tool presents the package,
   source and scope to the operator. Accept approval through the negotiated
   confirmation flow. For clients without that capability, return
   the exact CLI action for the operator. The CLI also supports installing a
   verified local archive entirely offline. Decline or cancellation leaves the
   analyzer missing. The same offer stays discoverable without repeatedly
   prompting on status or graph reads.
   [MCP elicitation](https://modelcontextprotocol.io/specification/2025-11-25/client/elicitation) ·
   [Multi-round-trip requests](https://ts.sdk.modelcontextprotocol.io/v2/migration/support-2026-07-28)
3. **Install and activate.** Bind approval to the selected artifact/version,
   destination and package store. Reject changed, expired or reused approvals
   that could authorize a different install. Check integrity before exposing
   installed files to the host. The next explicit sync adopts the installed
   analyzer in the same server process. A package already on disk is reused
   on the initial scan or sync that finds the first matching file. Graph queries
   see one published snapshot. Unavailable analysis is explicit until activation
   succeeds.

For the same catalog and scan policy, installing a package for existing files
keeps `source_state_id` stable. Sync compares installed eligible analyzers with
the published analysis configuration. Read-only preflight checks source freshness
and reports the configuration of the published graph without activating packages.
A successful activation publishes a new graph revision and invalidates the
existing snapshot token once. Later no-op syncs reuse that revision. Stage 1
specifies the upgrade of source discovery if its recognized-language policy
changes. Language counts and pending files honor the existing scan limits and
exclusion rules.

### One-Time Setup And Language Support Notices

Provide two opportunities to surface optional support links. Show the project
funding link once per local semidx profile during package onboarding. The CLI
entry point is `semidx-mcp packages status --onboarding`. For MCP, emit an
actionable notice with the first explicit `semidx_sync` for the profile. When
discovery first finds a recognized language with no analyzer in a working
copy, show one notice for that working copy and language. Include a language
request link and the project funding link when configured. A compatible package
awaiting installation or an existing analyzer unavailable on this platform
gets its ordinary installation or compatibility remedy. When setup and
language notices coincide, show the funding link once in the combined notice.

Keep the status and actionable links available on demand through package
status. In MCP, expose `request_language_url` and `funding_url` as separate
optional fields, with an explicit one-time notice signal for client display.
The server can track when it emits that signal. The client decides when it
can display it to the operator. Ordinary status and graph queries stay
read-only and do not consume a notice. Store notice history in the operator's
local semidx profile outside indexed working copies. Record the decision to
emit atomically so concurrent clients, reconnects, restarts, and repeated syncs
do not re-emit it. Key setup notices by profile and language notices by
working-copy root and catalog language ID. If local state is unwritable, keep
the links discoverable on demand and skip proactive notices.

Resolve links from project-maintained release configuration. Omit a link until
its destination is configured. Rendering a link performs no network request,
submits no issue, and shares no source or repository data. Funding is
voluntary and provides no package access or analysis entitlement. A GitHub
Sponsors page can be the project funding destination when set up by the
maintainer. [GitHub funding links](https://docs.github.com/en/repositories/managing-your-repositorys-settings-and-features/customizing-your-repository/displaying-a-sponsor-button-in-your-repository)

## Stages

### Stage 0 — Boundary And Reference Evidence

Record the bundled ReleaseSafe baseline and representative Clojure inputs for
default coverage and the accepted `--clojure-closed-root` rules. Include a
compiler-checked cross-file positive, a visibility counterexample and a provider
edit or removal that invalidates a reader. Use the Clojure REPL verification
workflow when inspecting Clojure behavior. Freeze the package status examples,
source versus analysis identity contract, and precise validation boundaries
for the private worker protocol. The initial worker operations are a
version handshake, per-unit context request, and per-unit analysis result.
Record invocation counts, wall time and peak memory for the bundled reference.

### Stage 1 — Detect Missing Languages And Schedule Activation

Extend `src/source/languages.zig`, discovery and the `Index.applyScan` path to
keep recognition, ingestion and analyzer availability distinct. Keep source
containers and observed byte hashes for known source units. Record missing
analysis as `analysis_unavailable`, and avoid running the frontend for those
units. On activation, schedule affected pending units and their registered
readers through the existing reconciliation path, including when their bytes
match the previous sync. Publish the resulting batch once. Add package status,
sync offers, and equivalent CLI status. Prove on the fixture that the Java
entities keep their IDs and that docs, excluded paths and unknown suffixes
cannot create package offers. Stage 1 can use a local test adapter to verify
scheduling before the real worker exists. Add one recognized language with no
analyzer to the fixture and verify that status distinguishes it from a missing
installable package. Implement the setup and unsupported-language notices on
the same discovery surface, with maintainer-configured optional links.

### Stage 2 — Install Verified Packages

Add the common manifest and local package store. Manifests describe package ID
and role, version, supported host release and protocol, platform, components,
archive digest, executable entry points, and licenses. Include signed release
metadata trusted by the host and digest verification of the archive and
installed payload. Cover `analyzer`, `runtime`, and `tools` roles while adding an
actual Clojure analyzer in Stage 3. Add `semidx-mcp packages install <id>`,
`semidx-mcp packages list`, and an explicit local archive option. Implement the
advertised MCP install tool with capability negotiation, including an echoed
opaque confirmation state for the supported modern flow. Fall back to the CLI for legacy clients or
clients without form support. The initial release uses only the operator's
approved first-party release source. Send package selection and platform as
needed for acquisition, with no repository paths, names, contents or dependency
inventory in the fetch request. Exercise tampered, incompatible, unsafe-path,
declined, concurrent and interrupted installs. The last verified store entry
remains usable after an unsuccessful install.

### Stage 3 — Package The Real Clojure Analyzer

Build Clojure's existing parser and frontend into a first-party worker artifact.
The optional distribution exercises the worker and cannot fall back to a
bundled Clojure parser. Keep Clojure's existing context and invalidation policy
at the host boundary. The worker requests the relevant namespaces from the
host, receives scoped context for the same unit bytes, and returns a validated
frontend batch. Bind every reply to the request and source digest. Validate
capabilities, ranges, entity references, external targets and their declared
dependencies before graph integration. Keep the worker local and lazy, reuse
it for compatible work, and reap it on exit. A worker crash or invalid result
leaves its affected units explicitly unavailable or stale under the index's
existing rules, with no partial batch published. A later sync can retry the
affected language.

Add a focused `zig build test-language-packages` lane using a real worker and
an isolated store. Compare graph content and incremental outcomes to the
bundled path for the Stage 0 fixtures, including closed-root context and edit
histories. Report worker startup, warm sync and memory costs against the
baseline. Keep the parser-free core lane independent of package setup.

### Stage 4 — Qualify The End-To-End Install And Activation

Run the optional distribution from a clean store. Start with Java, add Clojure,
sync, observe the offer, then decline once and verify Java queries and IDs.
Approve and install a release candidate, sync again, find the Clojure
definition, and confirm the expected `semidx_call_path`. Confirm that an old
snapshot token is rejected, the source identity is unchanged between install
and activation with the same source bytes, and a no-op sync does not republish.
Exercise a second checkout that already contains Clojure on first scan, an
already installed package with new source files, and a client without
elicitation. Prove the same sequence with a local archive on an offline host.
Exercise setup and known unsupported-language notices with configured links,
including simultaneous setup and detection, a restarted server using the same
profile, another working copy, and links absent from release configuration.
Compare an edit and deletion of the Clojure provider against a fresh process on
the final bytes. Update `SPEC.md`, MCP and install references, capability matrix,
README entry point, and `MEMORY.md` to match the verified behavior. Record exact
commands, artifacts, timings, and compatibility scope in the progress log.

## Verification And Closure

| Risk | Required proof |
| --- | --- |
| False discovery or misleading absence | Extension and exclusion tests plus a stdio fixture with known missing, unknown and active languages |
| Repeated or misleading support invitation | CLI and stdio checks for first setup, first detection of each unsupported language, repeat sync, reconnect, restart, on-demand links and absent funding configuration |
| Install without consent or unsafe artifact | CLI/MCP integration tests for decline, missing capability, changed artifact, invalid signature, malicious archive path, and interrupted install |
| Wrong frontend output or incompatible worker | Real bundled versus packaged equivalence, malformed protocol and mismatched request/byte identity tests |
| Whole-index rebuild or mixed snapshot | Stable unrelated IDs, unchanged source bytes on activation, invalidated token, and exact same-session versus fresh final graph comparison |
| Broken offline or existing workflows | Clean offline archive install, already-installed startup, failed worker with unaffected Java queries, and full bundled regression lane |

Before Zig changes, run `./scripts/check-zig-version.sh`. Before closure run
`zig fmt --check build.zig src tests`, `zig build test-core`, `zig build test`,
`zig build test-mcp`, `zig build test-language-packages`, `zig build preview-gate`,
`./scripts/check-plan-status.sh`, and `./scripts/check-register-status.sh`.
If the selected release platform or signing inputs are unavailable, finish the
independent checks, record the release proof as blocked, and resume that proof
when the required input is available. Independent review must accept the full
detect, approve, install and activate loop before plan closure.
