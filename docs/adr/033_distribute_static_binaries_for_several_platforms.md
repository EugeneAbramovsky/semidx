---
title: "Distribute static binaries for several platforms"
doc_type: "adr"
lifecycle: "accepted"
status: "accepted"
agent_action: "reference_for_context"
updated: "2026-12-21"
---

# 033: Distribute Static Binaries For Several Platforms

## Feature Or Dependency

`semidx-mcp` ships for macOS arm64 only. [Plan 041](../plans/041_linux_distribution.md)
adds Linux on x86-64 and arm64, and [Plan 042](../plans/042_windows_distribution.md)
adds Windows. Three things that worked for one platform do not carry over: the
tree-sitter runtime came from the build host's package manager, the npm command
was the native file itself, and one build served every user.

This record changes where the runtime of
[ADR 002](002_local_tree_sitter_parser_dependency.md) comes from and adds Node to
the npm package. It decides nothing about languages, tools, or results.

## Decision

- **The runtime is compiled from pinned source for every target.**
  `scripts/setup-tree-sitter-grammars.sh` checks out tree-sitter at a fixed commit
  beside the grammars, and `build.zig` compiles its `lib/src/lib.c`. Header and
  code come from that one checkout. `-Dtree-sitter-prefix` and
  `SEMIDX_TREE_SITTER_PREFIX` still link an installed runtime when set. There is no
  search of system directories any more, and an incomplete prefix fails.
- **Linux binaries are static and use musl**: `x86_64-linux-musl` for the baseline
  CPU and `aarch64-linux-musl`. They keep the C library's allocator.
- **Linux release binaries carry no debug information** (`-Dstrip`), because it is
  part of the file and doubles its size. A crash still prints addresses. macOS
  binaries are unchanged: their debug information was never in the file.
- **npm has one package per platform and one main package.** `semidx` names the
  platform packages as `optionalDependencies` at its exact version, and its command
  is a small Node launcher that starts the native binary. Node is a runtime of the
  npm package only. Homebrew and the archives run the native binary directly, and
  the repository's tooling stays within `sh` and Zig.

## Rationale

ADR 002 took the runtime from an install prefix because no local source existed,
and recorded that as a difference in availability, not in preference. A setup
step that already pins eight grammar repositories can pin a ninth. It gives every
target the same runtime version, removes a prerequisite, and makes cross-building
possible: a Homebrew archive only fits the machine it was installed on.

A glibc build would need a minimum version and a second build for systems without
glibc. A static musl binary starts on both.

npm accepts one file per command, so a package for several platforms needs
something that chooses. A shell script starts no extra process, but it has to
guess where npm, pnpm, or Yarn put the platform package, and it does not run on
Windows. Node resolves packages by its own rules and is present wherever npm is.
esbuild and Biome ship their native binaries this way. The cost is one more
process for users who install through npm.

Shipping every binary in one npm package was rejected: each user would download
all of them. Downloading the binary in a `postinstall` script was rejected: it
fails where scripts are disabled and adds a network source of its own.

## Constitutional Decision Test

1. **Semantic graph as source of truth.** Compatible. Only the origin of the
   parser runtime and the packaging change.
2. **Nodes as entities, not chunks.** Not applicable: no entity changes.
3. **Facts, unresolved assertions, and approximate assertions stay distinct.**
   Compatible. The complete Dubbo graph is identical on macOS and Linux, including
   every unresolved explanation.
4. **Stable semantic identity across edits.** Compatible. Paths keep one form on
   every platform, so the same content gives the same `source_state_id`.
5. **Incrementality and consistent observation.** Compatible. The full lane and
   the preview gate run on Linux.
6. **Language frontends preserve meaning.** Not applicable: no frontend changes.
7. **Consumers do not define the model.** Not applicable: the launcher passes
   bytes through and knows nothing about the protocol.
8. **Local operation without mandatory source-data transmission.** Compatible.
   Builds and index runs use no network. Setup downloads one more pinned source,
   and the launcher makes no connection.

## Consequences

- An existing checkout needs `scripts/setup-tree-sitter-grammars.sh` once more
  before the next full build. The build says so when the runtime is missing.
- A runtime update is a pin change in the setup script, verified like a grammar
  change.
- The runtime includes Unicode data files under their own license, so the
  third-party notices list it. The notices of `0.1.0` and `0.1.0-preview.5` did not.
- A crash report from a stripped binary names functions only with the help of an
  unstripped build of the same commit. Their addresses are close but not equal:
  the difference was 4 to 12 bytes in the test, enough to find the function and
  not always the line.
- Each platform adds a package to publish before the main one.

## Verification Evidence And Planned Checks

The [Plan 041 log](../reports/041_linux_distribution_progress.md) holds the
evidence: an incomplete prefix and a missing checkout fail, the static binaries
run on Alpine, the complete Dubbo graph is identical across platforms, and the
allocator comparison. The launcher and the packages are verified in Stages 3 and
4 of the plan.
