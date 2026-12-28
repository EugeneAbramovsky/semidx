# Changelog

All notable changes to semidx are documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project adheres to
[Semantic Versioning](https://semver.org/spec/v2.0.0.html). While the version is
`0.y.z`, the MCP interface is a preview and a minor release may change it.

Each version links its release notes under [docs/releases/](docs/releases/),
which hold the install steps, supported platforms, upgrade notes, and checksums.

## [Unreleased]

## [0.3.0] - 2026-12-28

[Release notes](docs/releases/v0.3.0.md).

### Added

- Experimental `semidx_impact` MCP query combining path-qualified endpoint
  lookup, incoming current facts (`CALLS` before `REFERENCES`), labelled
  `candidate_unresolved_mentions`, and bounded shortest call-path proof in one
  preflight-checked request without `snapshot.token` or `source_text`
  ([Plan 043](docs/plans/043_focused_impact_queries_and_typescript_receiver_calls.md)
  Stage 1). Full `semidx_health` now reports `preflight_scans` and
  `call_path: {enabled, candidate_budget}`.
- Narrow TypeScript same-class `private` `this.method(...)` `CALLS` facts
  (`frontend.typescript` `plan-043+ts-abi15`) and `typescript.accessibility`
  labels on methods for undecorated base-less top-level classes within local
  lexical `this` scope and without observed property mutation
  ([ADR 034](docs/adr/034_typescript_same_class_private_this_calls.md)).
- `semidx_references` and `semidx_impact` list `unanalyzed_calls`: the lines
  with a call by that name in code semidx does not analyze, such as a
  constructor, a field initializer, or a test block. Before, an answer said
  nothing about them in any language. A `semidx_call_path` that finds no path
  reports how many there are
  ([ADR 037](docs/adr/037_tell_where_calls_were_not_analyzed.md)).
- Functions of the container a Zig function returns
  (`fn List(comptime T: type) type { return struct { ... }; }`) are definitions,
  and their calls are analyzed
  ([ADR 038](docs/adr/038_cover_functions_of_a_returned_zig_container.md)).
- `--exclude <dir>` leaves a directory out of the index, for example generated
  copies that git ignores. Full `semidx_health` lists what was left out as
  `excluded` ([ADR 036](docs/adr/036_leave_out_directories_named_by_path.md)).
- `--test-path <path>` names files or directories that hold test code besides
  those told by role, directory, or file name. Full `semidx_health` reports the
  rule as `test_code`.

### Changed

- The server instructions open with the questions semidx answers better than text
  search and those it does not, and tool descriptions start with the question the
  tool answers.
- `semidx_references` answers in lines by default (`detail: "lines"`), one
  `path:line caller` per place, and lists the candidates when several files
  define the name. Claims from test code are left out and counted; `tests:
  "include"` or `"only"` lists them. A client that reads objects passes
  `detail: "compact"`
  ([ADR 035](docs/adr/035_answer_references_in_lines_and_count_tests_apart.md)).
- `scripts/semidx-mcp.sh` runs the installed `semidx-mcp` release by default
  (keeping `--installed` for compatibility) and runs `<checkout>/zig-out/bin/semidx-mcp`
  only when `--dev` is given for that `semidx` checkout itself.

### Fixed

- A server built from source with `-Doptimize=ReleaseFast` on macOS gives memory
  back after every changed sync. Before, it grew from 217 MB to 1.7 GB with 4,050
  Java files. Published binaries never had this: they are built with
  `ReleaseSafe`, which uses another allocator.
- Antigravity quick-start instructions register `semidx-mcp` globally without
  `--root "$PWD"` (`agy mcp add semidx "$(command -v semidx-mcp)"`), so
  `~/.gemini/config/mcp_config.json` indexes whichever workspace is open instead
  of pinning every project to one directory.

## [0.2.0] - 2026-12-21

[Release notes](docs/releases/v0.2.0.md).

### Added

- Prebuilt static binaries for Linux x86-64 and arm64, in the GitHub release,
  through npm, and through Homebrew on Linux
  ([ADR 033](docs/adr/033_distribute_static_binaries_for_several_platforms.md)).
- `semidx_health` reports under `updates.running_binary` when the installed
  `semidx-mcp` has replaced or removed the running one, and `semidx_sync`
  reports the same.
- `semidx_health` reports the release date of the build under `updates.release`
  and reminds you to look for a newer release once it is 90 days old.
- `--update-reminder-days <n>` sets that threshold; `0` turns the reminder off.
- npm packages `semidx-darwin-arm64`, `semidx-linux-x64`, and
  `semidx-linux-arm64`, each holding one platform's binary; `semidx` installs
  only the one for your machine.

### Changed

- The npm `semidx-mcp` command is a Node.js script that starts the platform
  binary, so the MCP client needs `node` on its `PATH`. Homebrew and the
  archives run the binary directly.
- `npm install --omit=optional` leaves out the binary; the command then names
  the missing package and exits 1.
- The Homebrew formula serves macOS and Linux.
- A crash prints the addresses of its stack trace.
- Building from source no longer needs an installed tree-sitter: the setup
  script checks out the runtime at a pinned commit, and `zig build` compiles it.

### Fixed

- `THIRD_PARTY_NOTICES.md` lists the license of the Unicode data files in the
  tree-sitter runtime, which `0.1.0` and `0.1.0-preview.5` shipped without
  listing it.

## [0.1.0] - 2026-12-20

[Release notes](docs/releases/v0.1.0.md).

### Added

- TypeScript analyzer for `.ts` and `.tsx`: definitions, calls within a file and
  through relative ES imports, and type references
  ([ADR 032](docs/adr/032_add_minimal_typescript_frontend.md)).
- Listing in the MCP Registry as `io.github.EugeneAbramovsky/semidx`.

### Changed

- Zig call paths follow struct functions called by struct name and calls on
  parameters with an explicit struct type
  ([ADR 031](docs/adr/031_resolve_zig_container_qualified_and_typed_receiver_calls.md)).
- Directories named `dist` and `.next` are excluded from every scan.
- `source_state_id` uses the encoding `semidx-source-state-v3`, so ids from
  `0.1.0-preview.5` do not match.
- npm publishes `semidx` under `latest`.

### Fixed

- `semidx-mcp` no longer overwrites the beginning of a regular file that
  already holds output when stdout or stderr is redirected to it.

## [0.1.0-preview.5] - 2026-12-06

[Release notes](docs/releases/v0.1.0-preview.5.md).

### Added

- Prebuilt binary for macOS 15 or later on Apple silicon, through GitHub, npm
  (`semidx@preview`), and the Homebrew tap `eugeneabramovsky/tap`.
- Analyzers for Python, Elixir, Kotlin, and Swift
  ([ADR 015](docs/adr/015_add_minimal_python_frontend.md),
  [ADR 016](docs/adr/016_add_minimal_elixir_frontend.md),
  [ADR 017](docs/adr/017_add_minimal_kotlin_frontend.md),
  [ADR 018](docs/adr/018_add_minimal_swift_frontend.md)).
- `semidx_call_path`: one shortest chain of current calls between two
  definitions, with each call site, or the reason none was found
  ([ADR 027](docs/adr/027_explain_impact_with_bounded_call_paths.md)).
- `semidx_sync`, which compares the working copy with the published snapshot
  ([ADR 014](docs/adr/014_distinguish_snapshot_analysis_from_working_copy_sync.md)).
- `--kotlin-closed-root` and `--clojure-closed-root`
  ([ADR 023](docs/adr/023_kotlin_cross_file_symbols_within_explicit_jvm_roots.md),
  [ADR 028](docs/adr/028_clojure_aliased_calls_within_a_closed_source_root.md)),
  reported by `semidx_health` with `detail: "full"`.

### Changed

- Cross-file call facts for all seven languages, within the scope their ADRs
  admit.
- Graph-reading tools refuse to answer from a snapshot that no longer matches
  the working copy.
- Built with Zig 0.17.1.

## [0.1.0-preview.4] - 2026-09-21

[Release notes](docs/releases/v0.1.0-preview.4.md).

### Added

- Java class-qualified static calls, interface declarations and their methods,
  and calls on covered value receivers and `this`
  ([ADR 009](docs/adr/009_java_static_calls.md),
  [ADR 012](docs/adr/012_java_value_receiver_calls.md)).
- `semidx_references` returns bounded `unresolved_mentions`: unresolved claims
  that wrote the target definition's exact name.

### Changed

- Java type resolution stops at the source-root visibility boundary and admits
  single-type imports inside it; declared supertypes are recorded as references.
- Unresolved designators are structured names instead of source-expression
  text.
- Anchored relationship queries use direct indexes instead of broad scans.

## [0.1.0-preview.3] - 2026-09-18

[Release notes](docs/releases/v0.1.0-preview.3.md).

### Added

- `semidx_outline`, the first orientation tool after `semidx_health`.
- `max_response_bytes` on list tools, with `budget_exhausted`,
  `omitted_by_budget`, `narrowing_hints`, and snapshot-bound continuation
  cursors.
- `direction` and `depth` on `semidx_context`, up to three steps.

### Changed

- `semidx_references` defaults to `detail: "compact"`.

## [0.1.0-preview.2] - 2026-09-17

[Release notes](docs/releases/v0.1.0-preview.2.md).

### Added

- Zig functions inside top-level containers are definitions, and calls through
  `const alias = @import("relative/path.zig")` are cross-file facts
  ([ADR 006](docs/adr/006_allow_narrow_zig_member_definitions_and_local_import_calls.md)).

### Changed

- A scan registers every added unit before analyzing any, so the graph does not
  depend on file order.
- Renaming a container reports its members' identity loss with their
  replacements instead of a removal and a creation.

## [0.1.0-preview.1] - 2026-09-17

[Release notes](docs/releases/v0.1.0-preview.1.md).

### Added

- Local MCP stdio server `semidx-mcp`, built from source, usable against any
  repository root with `--root`.
- Tools for health, repository maps, definition lookup, references and calls,
  graph context, and refresh, over Java, Clojure, and Zig.

[unreleased]: https://github.com/EugeneAbramovsky/semidx/compare/v0.3.0...HEAD
[0.3.0]: https://github.com/EugeneAbramovsky/semidx/compare/v0.2.0...v0.3.0
[0.2.0]: https://github.com/EugeneAbramovsky/semidx/compare/v0.1.0...v0.2.0
[0.1.0]: https://github.com/EugeneAbramovsky/semidx/compare/v0.1.0-preview.5...v0.1.0
[0.1.0-preview.5]: https://github.com/EugeneAbramovsky/semidx/compare/v0.1.0-preview.4...v0.1.0-preview.5
[0.1.0-preview.4]: https://github.com/EugeneAbramovsky/semidx/compare/v0.1.0-preview.3...v0.1.0-preview.4
[0.1.0-preview.3]: https://github.com/EugeneAbramovsky/semidx/compare/v0.1.0-preview.2...v0.1.0-preview.3
[0.1.0-preview.2]: https://github.com/EugeneAbramovsky/semidx/compare/v0.1.0-preview.1...v0.1.0-preview.2
[0.1.0-preview.1]: https://github.com/EugeneAbramovsky/semidx/releases/tag/v0.1.0-preview.1
