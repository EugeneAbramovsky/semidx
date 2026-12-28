# Project Memory

Current implementation reality and near-term operating context. This file is a
bounded index, not a changelog: prefer concise current facts plus links to the
documents that own history, rationale, and evidence.

## Orientation

- `semidx` is defined by
  [ARCHITECTURE_CONSTITUTION.md](ARCHITECTURE_CONSTITUTION.md): an incrementally
  maintained semantic graph of a codebase that provides exact program
  relationships for search, AI context, navigation, impact analysis, and future
  incremental analysis and compilation tooling.
- The constitution is **RATIFIED - 2026-09-13** and frozen by §18. Do not edit,
  clarify, relax, strengthen, or reinterpret it in place. A contradiction means
  fork, not local exception.
- [ARCHITECTURE_RATIONALE.md](ARCHITECTURE_RATIONALE.md) owns explanatory design
  reasoning, [CONFORMANCE.md](CONFORMANCE.md) owns constitutional scenario
  families, [SPEC.md](SPEC.md) owns changing requirements and semantic contract
  lifecycle, and [CORE.md](CORE.md) owns the shared-core roster.
- [RULES.md](RULES.md) is the always-loaded agent rule kernel. Detailed process
  lives in [docs/agent-policy/](docs/agent-policy/), and task procedures live in
  [.agents/skills/](.agents/skills/).

## Current Decisions

- [ADR 001](docs/adr/001_choose_zig_implementation_language.md) chooses Zig.
  The exact compiler version is in [`.zigversion`](.zigversion). See
  [tooling policy](docs/agent-policy/tooling.md#zig-addendum) for the preflight
  and upgrade procedure.
- [ADR 002](docs/adr/002_local_tree_sitter_parser_dependency.md) owns the local
  tree-sitter C adapter and pinned grammar setup; build/index never fetch.
- [ADR 003](docs/adr/003_reject_name_match_assertions.md) forbids unique-name
  matching as semantic authority. [ADR 004](docs/adr/004_allow_java_same_package_type_resolution.md)
  admits narrow same-package Java type resolution, bounded by
  [ADR 008](docs/adr/008_java_visibility_boundaries.md)'s derived source roots.
- [ADR 005](docs/adr/005_add_zig_frontend_and_local_mcp_preview.md) admits the
  Zig frontend and experimental MCP consumer.
  [ADR 006](docs/adr/006_allow_narrow_zig_member_definitions_and_local_import_calls.md)
  admits direct container-member definitions and exact relative-import calls,
  not general member lookup, dispatch, package imports, or shared-core imports.
- Minimal frontends: ADR [015](docs/adr/015_add_minimal_python_frontend.md) Python,
  [016](docs/adr/016_add_minimal_elixir_frontend.md) Elixir,
  [017](docs/adr/017_add_minimal_kotlin_frontend.md) Kotlin, and
  [018](docs/adr/018_add_minimal_swift_frontend.md) Swift, each excluding its
  toolchain's build directories from default scans. Elixir extensions:
  ADR [019](docs/adr/019_elixir_cross_unit_calls_and_module_narrowings.md)–[021](docs/adr/021_elixir_behaviours_kernel_except_and_multi_target_defimpl.md)
  (Plans 022–024). Swift member calls within one SwiftPM target:
  [ADR 022](docs/adr/022_swift_member_calls_within_swiftpm_targets.md)
  ([Plan 025](docs/plans/025_swift_member_calls_within_swiftpm_targets.md), completed).
- [ADR 028](docs/adr/028_clojure_aliased_calls_within_a_closed_source_root.md)
  admits explicit Clojure alias calls in an opt-in closed source root
  ([Plan 034](docs/plans/034_cross_file_call_paths_for_all_preview_languages.md) Stage 2).
  [ADR 032](docs/adr/032_add_minimal_typescript_frontend.md) admits the minimal
  TypeScript frontend and explicit relative ES-import calls ([Plan 039](docs/plans/039_minimal_typescript_frontend.md));
  [ADR 034](docs/adr/034_typescript_same_class_private_this_calls.md) adds
  same-class `private` `this.method(...)` calls ([Plan 043](docs/plans/043_focused_impact_queries_and_typescript_receiver_calls.md)).

## Implementation Reality

- The source tree contains the rebuilt first vertical slice: an in-memory graph
  over Java, Clojure, Zig, Python, Elixir, Kotlin, Swift, and TypeScript source
  units under `src/`, `tests/`, and `fixtures/`. TypeScript discovers `.ts` and
  `.tsx` (excluding `.d.ts`) and records covered definitions, same-file bare
  value calls, explicit relative ES-import calls/type references, provider
  dependencies, `.js`/`.jsx`/`.d.ts` and `package.json` guards, and exact-path `Upkeep`
  under [ADR 032](docs/adr/032_add_minimal_typescript_frontend.md).
- Main commands: `zig build test-core`, `zig build test`,
  `zig fmt --check build.zig src tests`, `zig build run -- <files>`,
  `zig build mcp -- --root <dir>`, `zig build test-mcp`, `zig build dogfood`,
  `zig build preview-gate`, and opt-in `zig build adoption-measure` /
  `zig build test-adoption-measure`. The format check names its paths because
  `zig fmt --check .` can never pass: `fixtures/` holds source that is
  deliberately unparsable. `zig build test-core -Doptimize=fast` also
  runs the query work-bound proof at external scale, which a debug build skips.
- `zig build preview-gate` is the one canonical local habit-loop gate
  ([specification](docs/mcp/habit_loop_gate.md)): the dogfood proofs as its
  `repository-copy` profile plus a `fixture` profile over a temporary root that
  proves honest degradation. Named hard gates fail it; latency and sizes are
  printed observations only. It is not a release and not part of
  `zig build test`.
- Full build prerequisites are local. `./scripts/setup-tree-sitter-grammars.sh`
  prepares the pinned grammars, the pinned tree-sitter runtime source, and
  `translate-c` for the pinned compiler from a copy of its sources in this
  repository's release `build-inputs-translate-c`, accepted only with the pinned digest
  ([ADR 039](docs/adr/039_keep_a_copy_of_the_binding_generator_sources.md)). `build.zig` compiles the runtime for the
  target and generates bindings from its header, unless `-Dtree-sitter-prefix`
  names an installed one ([ADR 002](docs/adr/002_local_tree_sitter_parser_dependency.md),
  [ADR 033](docs/adr/033_distribute_static_binaries_for_several_platforms.md)).
  `build.zig.zon` declares no fetched dependencies.
- `src/core/` is parser-free Zig core: model, strings, source registry,
  frontend contract, graph, dependencies, reconcile, and index orchestration.
  `zig build test-core` must pass with `-Dgrammars-dir=/nonexistent`.
- `src/frontend/tree_sitter.zig` is the only C ABI adapter.
  `src/frontends/{java,clojure,zig,python,elixir,kotlin,swift,typescript}.zig`
  translate syntax into shared core assertions and extension payloads;
  `src/root.zig` assembles `Index`, and `src/main.zig` is a developer CLI.
- Source-unit identity is not path identity: path-stable edits and exact
  single-file moves preserve unit identity; move-plus-edit is removal + addition.
- Reconciliation is the sole write path. Entity identity uses semantic evidence,
  never byte ranges, frontend-local ids, or tree-sitter node ids.
- Assertions carry producer, resolution (`fact`, `unresolved`, `approximate`),
  and independent freshness (`current`, `stale`). `Graph` is mutable;
  `Snapshot` is immutable and builds CSR adjacency indexes in `publish`
  ([Plan 011](docs/plans/011_external_scale_graph_query_indexes.md)).
- Unresolved designators carry `name` plus `qualifier` only where the prefix
  names a known scope ([ADR 010](docs/adr/010_designator_is_a_structured_name.md)).
  `semidx_references` returns relationships and separate same-language
  `unresolved_mentions` (never establishing edges, [ADR 003](docs/adr/003_reject_name_match_assertions.md)).
- Java cross-unit facts need [ADR 004](docs/adr/004_allow_java_same_package_type_resolution.md)'s
  rule, a provider dependency, and [ADR 008](docs/adr/008_java_visibility_boundaries.md)'s
  source-root visibility; single-type imports resolve inside it, on-demand and
  static imports never do, and `Upkeep` reanalyzes declarers, importers, and
  member and hierarchy readers ([matrix](docs/spec/capability_matrix.md#java)).
- Zig covers top-level `fn` definitions, top-level container declarations bound
  directly to struct/enum/union/opaque expressions, and named `fn` members
  directly inside them (`container_path` = container name). In every covered
  body, a bare call resolves to the unit's one top-level function of that name,
  and `alias.foo(...)` resolves to the one `zig.export = callable` top-level
  `pub fn foo` of the unit a top-level `const alias = @import("relative.zig")`
  names, with a provider dependency. [ADR 031](docs/adr/031_resolve_zig_container_qualified_and_typed_receiver_calls.md)
  adds `S.f(...)`, `alias.S.f(...)`, and calls on parameters typed as a covered
  struct, plus exact-path reads of absent imports ([Plan 038](docs/plans/038_zig_container_and_typed_receiver_calls.md),
  completed; [capability matrix](docs/spec/capability_matrix.md#zig)).
- Python (Level 4, [ADR 024](docs/adr/024_python_cross_unit_imports_closed_classes_and_module_calls.md), [ADR 025](docs/adr/025_python_mro_super_typed_receivers_and_reexports.md), [ADR 026](docs/adr/026_python_type_checking_generics_stubs_and_coverage.md)):
  `.pyi` as type evidence and `.py` as runtime evidence, PEP 420, `python_modules` + `python_hierarchy`
  (type evidence only; method calls stay unresolved as dynamic dispatch, ADR 025; the candidate pilot,
  [Plan 030](docs/plans/030_python_method_call_candidates.md), closed after its baseline with no producer),
  `if TYPE_CHECKING:`, `TypeAlias`, type/base/decorator `REFERENCES`, `python_coverage`, rules checked on the
  [pinned CPython](docs/agent-policy/tooling.md#python-frontend-addendum) ([capability matrix](docs/spec/capability_matrix.md#python)).
  [Plan 029 acceptance](docs/reports/029_python_level_4_type_checking_generics_stubs_and_coverage_progress.md#review-round-11-2026-12-03)
  records the accepted source and coverage limits.
- Elixir covers `defmodule`, `defprotocol`, single/inline/multi-target `defimpl`,
  `def`/`defp`/`defmacro`/`defmacrop`/`defguard`/`defguardp`, `defdelegate`,
  `defstruct`/`defexception`, and `ExUnit.Case` `test`/`setup`/`setup_all`
  entities, with local, `import Kernel, except:`, closed `import`, `defdelegate`,
  and alias/`__MODULE__` `CALLS` plus capture/`%Struct{}`/`defimpl`/`@behaviour`
  `REFERENCES` across visible `.ex` Mix units and `Upkeep` reader hints/aspects,
  pinned to Elixir 1.20.5 ([tooling.md](docs/agent-policy/tooling.md#elixir-frontend-addendum);
  [ADR 016](docs/adr/016_add_minimal_elixir_frontend.md)–[ADR 021](docs/adr/021_elixir_behaviours_kernel_except_and_multi_target_defimpl.md);
  [matrix](docs/spec/capability_matrix.md#elixir)).
- Kotlin covers top-level classes, interfaces, objects, and functions plus direct
  methods; same-unit call facts follow ADR 017 (pinned compiler,
  [matrix](docs/spec/capability_matrix.md#kotlin)). The opt-in
  `--kotlin-closed-root` adds [ADR 023](docs/adr/023_kotlin_cross_file_symbols_within_explicit_jvm_roots.md)'s
  cross-file signature `REFERENCES`, zero-argument top-level `CALLS`, and
  zero-argument calls on simply typed parameters (Plan 026); a skipped directory
  inside a root keeps it open ([030](docs/followups/030_kotlin_closed_root_skipped_directories.md));
  full `semidx_health` reports each Kotlin and Clojure closed root's state.
- Swift covers top-level types, protocols, functions, file-scope extensions
  (merged by header), typealiases, and a `Package.swift` package binding, plus
  direct methods. A call is a fact inside a closed `private`/`fileprivate` type
  under ADR 018, or across one conventional SwiftPM target under
  [ADR 022](docs/adr/022_swift_member_calls_within_swiftpm_targets.md) through
  `swift_modules` (`.external` targets, provider dependencies, `Upkeep` scope
  and name aspects, scope open over scan gaps; [matrix](docs/spec/capability_matrix.md#swift)).
- `Index.applyScan` registers every added unit before analyzing any, and
  `Upkeep` reanalyzes a unit that read a provider analyzed later in the same
  batch; scan renames and `Index.renameUnit` seed dependency propagation. So a
  scan's graph does not depend on path order.
- Reconciliation reports a renamed container's members as identity loss with a
  same-name replacement under the new container (`sameNameElsewhere`), for
  every frontend, instead of removal plus creation.
- Clojure, with the opt-in `--clojure-closed-root`
  ([ADR 028](docs/adr/028_clojure_aliased_calls_within_a_closed_source_root.md)),
  resolves `(alias/name ...)` in an ordinary `defn` of an admitted unit to the one
  public fixed-arity `defn` of the required namespace's `.clj` resource in the root
  (`clojure_resources`, resource-path hints and aspects in `Upkeep`;
  [matrix](docs/spec/capability_matrix.md#clojure)).
- `semidx-mcp` is the experimental local stdio preview. It scans one local root,
  publishes one snapshot, serves both the current `2026-07-28` stateless MCP
  shape and the legacy initialized `2025-06-18` shape, and exposes
  `semidx_sync` (the recommended first call), `semidx_health`,
  `semidx_outline`, `semidx_repo_map`, `semidx_find_definitions`,
  `semidx_references`, `semidx_context`, `semidx_refresh` (a compatibility
  alias sharing `semidx_sync`'s coordinator and result shape), and, only under
  complete Jev ranking consent, the experimental `semidx_rank_context`
  ([ADR 013](docs/adr/013_optional_jev_ranking_projection.md),
  [Plan 015](docs/plans/015_optional_jev_ranking_projection.md)).
- `semidx_call_path` returns one shortest chain of current fact `CALLS` between
  two live, current definitions, with each hop's call site and producer, by a
  BFS in `src/mcp/call_path.zig` charged per raw outgoing candidate
  ([ADR 027](docs/adr/027_explain_impact_with_bounded_call_paths.md),
  [Plan 032](docs/plans/032_bounded_call_paths_for_impact_analysis.md)).
  Endpoint ids require `snapshot.token` from `semidx_find_definitions`.
  Qualified budget: 100,000 (`--call-path-max-candidates` lowers only).
  Experimental `semidx_impact` ([Plan 043](docs/plans/043_focused_impact_queries_and_typescript_receiver_calls.md)
  Stage 1) composes locator lookup, incoming facts (`CALLS` first),
  `candidate_unresolved_mentions`, and the same BFS in one preflight scan
  without `snapshot.token`; full `semidx_health` exposes `preflight_scans` and
  `call_path: {enabled, candidate_budget}`. No result carries source text.
- MCP results return graph values only by default, with per-claim resolution,
  freshness, and producer (`semantic_contract_version: null`), plus
  `snapshot.source_state_id` and `working_copy.status`; every graph-reading tool
  except `semidx_health` fails closed on a mismatch
  ([ADR 014](docs/adr/014_distinguish_snapshot_analysis_from_working_copy_sync.md),
  [Plan 016](docs/plans/016_trustworthy_working_copy_sync.md)).
- MCP schemas and validation share `src/mcp/tools.zig`. Map, context, and
  health default to compact; references answers in lines and counts claims from
  tests apart ([ADR 035](docs/adr/035_answer_references_in_lines_and_count_tests_apart.md)). `--exclude <dir>` leaves directories out by path; `.gitignore` is not read ([ADR 036](docs/adr/036_leave_out_directories_named_by_path.md)). Calls no claim covers are found by a second walk (`src/frontends/unanalyzed_calls.zig`) and listed as `unanalyzed_calls` ([ADR 037](docs/adr/037_tell_where_calls_were_not_analyzed.md)). Map omits existence provenance. Full health
  adds graph counts and coverage. Effective closed-root settings require launch
  arguments ([MCP discovery requirement](SPEC.md#mcp-capability-discovery)).
- Plan 009 provides progressive outline/map discovery, whole-item response
  budgets (32000 structured bytes by default), narrowing hints, authenticated
  snapshot-bound cursors, and context traversal to depth 3. These are consumer
  mechanics, not graph semantics; exact fields and limits belong to the
  [MCP reference](docs/mcp/local_preview.md#detail-levels-and-budgets).
- `semidx_sync` (identity `semidx-source-state-v3`, skipped directories and `.js`/`.jsx`/`.d.ts`/`package.json` neighbors included) keeps snapshot and identity paired on failure,
  rebuilds from the same scan after a failed reconciliation, and skips
  reconciliation when nothing changed (`src/mcp/sync.zig`);
  [Follow-up 028](docs/followups/028_java_new_package_refresh_allocation_failure.md)
  records a recovery crash on allocation failure for a new Java package.
- `scripts/semidx-mcp.sh` is the stable local launcher for agents: it runs the
  installed release by default (`--installed` stays accepted) and runs the
  `zig-out` source build only with `--dev` on this `semidx` checkout
  ([tooling.md](docs/agent-policy/tooling.md#which-semidx-mcp-agents-run),
  [032](docs/followups/032_launcher_defaults_to_source_build_outside_semidx.md)). `scripts/start-mcp-server.sh` and `scripts/mcp-stdio.sh` remain aliases.
- Product `0.1.0-preview.4` is tagged and pushed at `e095d95`, without a GitHub
  release; history belongs to the [release notes](docs/releases/v0.1.0-preview.4.md).
- `0.3.0` (`8f0e86d`; macOS 15+ arm64, Linux x86-64 and arm64) is published as
  GitHub release `v0.3.0`, npm `semidx` (`latest` and `preview`) with
  `semidx-darwin-arm64`, `semidx-linux-x64`, and `semidx-linux-arm64`, Homebrew
  `eugeneabramovsky/tap/semidx`, and MCP Registry
  `io.github.EugeneAbramovsky/semidx` (procedure: [Plan 041](docs/plans/041_linux_distribution.md)).
  `scripts/package-release.sh` builds `macos-arm64`,
  `linux-x64`, and `linux-arm64` (static musl, stripped) from one commit: archives,
  one npm package per platform, and `semidx`, whose command is a Node launcher
  that starts the platform binary
  ([ADR 033](docs/adr/033_distribute_static_binaries_for_several_platforms.md)).
  `.github/workflows/verification.yml` runs the core, full, `preview-gate`, and
  static-binary lanes on Ubuntu x86-64 and arm64 for pushes to `dev` and `main`.
  Windows is next ([Plan 042](docs/plans/042_windows_distribution.md)).
- `semidx_health` reports `updates`: whether the started file was replaced, and
  the age of a release build with a reminder after `--update-reminder-days`
  (default 90). No network access. pnpm keeps each version under its own path,
  so a pnpm update is not reported.
- No persistence, HTTP, gRPC, stable CLI contract, `contracts/` schemas,
  resources, prompts, subscriptions, file watching, binaries for Intel
  Macs or Windows, remote service dependency, vectors, embeddings,
  RAG, or retrieval pipeline.
- No published semantic contract version. Current core admissions are
  unversioned implementation guidance only.
- No admitted shared-core `module` or `IMPORTS`.
- Fixture coverage for Java, Clojure, Zig, Python, Elixir, Kotlin, Swift, and
  TypeScript is scoped in the [preview capability matrix](docs/spec/capability_matrix.md).
  No arbitrary TypeScript receiver/method dispatch, public/protected/`#private`
  `this.m()`, `super.m()`, `new C()`, JSX `<Comp />`, default imports, re-exports,
  `tsconfig.json`/`package.json`, `.d.ts`/`@types/*`/`.js`, or SQL ([Idea 015](docs/ideas/015_cross_language_edges.md)).
- Python intentional non-scope: runtime-mutating decorators, untyped value receivers, dynamic
  `importlib`/`__getattr__`, `.venv` packages. Open gap: `X | None` on `TypedDict`/`NamedTuple` ([Follow-up 027](docs/followups/027_python_union_annotations_on_typeddict_and_namedtuple.md)).
- No Elixir framework/custom `use` (`Phoenix.*`, `Ecto.*`, `Plug.*`, `__using__/1`),
  `import Kernel, only:`, `Record`, `defoverridable`, `@callback` entities,
  runtime `defimpl` dispatch on `Proto.fun(x)`, templates, or cross-umbrella
  `mix.exs` dependencies ([Follow-up 025](docs/followups/025_elixir_remaining_macro_and_protocol_surface.md)).
- No Swift `enum`/`actor`, top-level, receiver, protocol, or cross-target calls,
  `init`/properties, or macro and `#if` evaluation ([Follow-up 026](docs/followups/026_swift_module_and_extension_resolution.md)).
- No Kotlin call facts for calls with arguments, calls after a parameter read or in
  lambdas, extensions, or build-file inputs, even in closed roots ([Follow-up 024](docs/followups/024_kotlin_package_and_receiver_coverage.md)).
- No Java on-demand or static import resolution, qualified names, nested classes,
  inherited target selection, classpath symbols, enum/record/annotation targets,
  interface constants, or build descriptors: cross-module visibility a build
  tool would permit stays unresolved
  ([Follow-up 011](docs/followups/011_java_cross_module_visibility.md)).
- No Clojure lexical-scope model beyond the conservative same-unit rules, and no
  cross-unit Clojure resolution beyond the opt-in alias rule of ADR 028
  ([Follow-up 008](docs/followups/008_clojure_lexical_scope_coverage.md)).
- No Zig package imports, lookup beyond ADR 006 and ADR 031, calls through
  fields or locals, comptime semantics, generics, or nested containers.
- No executable conformance suite yet; conformance remains documented scenario
  material unless a requirement adopts a specific check.

## Active Constraints And Risks

- The graph-authority boundary is load-bearing: approximate and text-derived
  mechanisms may discover, rank, and render, but only graph-established evidence
  may create program relationships.
- Unsupported constructs, unavailable analysis, unresolved assertions,
  approximate evidence, stale claims, and confirmed absence must stay visible and
  distinguishable.
- Local operation remains mandatory. Source-derived outbound data requires
  explicit opt-in for the destination and data involved.
- Documentation drift is controlled by
  [docs/agent-policy/documentation.md](docs/agent-policy/documentation.md):
  source-of-truth edits, ADRs, staged plans, release handoffs, and plan closure
  must check the relevant owners and either align them or record residual risk.
- README presentation and routing follow the [stewardship policy](docs/agent-policy/documentation.md#readme-stewardship).
- `MEMORY.md` is intentionally bounded. Compress stale detail into links to
  ADRs, reports, plans, follow-ups, specs, or implementation files instead of
  appending history.
- Constitution freeze enforcement is cryptographic via
  `scripts/check-constitution-freeze.sh` and
  `scripts/constitution.freeze.sha256`.
- Pre-push enforces memory freshness (`scripts/check-memory-freshness.sh`),
  plan/progress-log status agreement (`scripts/check-plan-status.sh`), and
  ADR/follow-up register agreement with frontmatter
  (`scripts/check-register-status.sh`).
- External Java measurement has two developer-only harnesses:
  `zig build claim-sample` (`src/claim_sample.zig`) and `zig build designator-shape`
  (`src/designator_shape.zig`), written in Zig ([tooling.md](docs/agent-policy/tooling.md);
  [017](docs/followups/017_plan_012_external_evidence_reproducibility.md)).
  `zig build call-path-measure` (`src/call_path_measure.zig`) measures
  `semidx_call_path` budgets in process ([Plan 032 Stage 3](docs/reports/032_bounded_call_paths_for_impact_analysis_progress.md#stage-3-qualify-the-candidate-budget-2026-12-05)).
  External baseline on apache/dubbo `df9c5e1`: 92,637 facts, 138,222 unresolved
  ([Plan 013 Stage 0](docs/reports/013_unresolved_mentions_from_the_callee_anchor_progress.md)).
- Known implementation risks live in progress-log residual-risk sections and
  [docs/followups/README.md](docs/followups/README.md). The load-bearing ones:
  Java coverage, not its boundary, is what limits it — receiver-qualified and
  class-name-qualified calls dominate what stays unresolved, and a supertype with
  no indexed source keeps every simple type name in that class body unresolved
  ([020](docs/followups/020_java_external_supertype_leaves_the_chain_open.md));
  definition renames are identity loss; a file moved and changed in one rescan
  loses identity; dependency invalidation is intentionally coarse and
  transitive; a parse cancelled by the 8 MiB budget leaves the next unit of that
  language misread, reachable only through `semidx-dev` ([Plan 038 F1](docs/reports/038_zig_container_and_typed_receiver_calls_progress.md#findings)); unit ids
  and interned strings are not reclaimed while the graph lives;
  `Snapshot` string borrowing and default-current query discipline are
  conventions rather than type-enforced boundaries.

## Near-Term Priorities

- Build the application's first end-to-end workflow for explaining a call path
  using the preview query delivered by
  [Plan 032](docs/plans/032_bounded_call_paths_for_impact_analysis.md).
  Follow [the adoption strategy](docs/design/002_product_adoption_strategy.md)
  and prioritize further coverage by gaps that repeatedly block real work.
- [Plan 034](docs/plans/034_cross_file_call_paths_for_all_preview_languages.md),
  [Plan 037](docs/plans/037_first_installable_mcp_preview.md),
  [Plan 038](docs/plans/038_zig_container_and_typed_receiver_calls.md),
  [Plan 039](docs/plans/039_minimal_typescript_frontend.md) (TypeScript frontend,
  [log](docs/reports/039_minimal_typescript_frontend_progress.md)), and
  [Plan 043](docs/plans/043_focused_impact_queries_and_typescript_receiver_calls.md)
  ([log](docs/reports/043_focused_impact_queries_and_typescript_receiver_calls_progress.md))
  are closed; standalone `.sql` waits for
  [Idea 015](docs/ideas/015_cross_language_edges.md).
- [Roadmap adoption levels](docs/design/001_project_roadmap.md#adoption-levels)
  prioritize task value, context cost, Java relationships, installation, and
  sustained local sessions, with early memory screening.
- Active work: [Plan 017](docs/plans/017_adoption_baseline_and_priority_selection.md)
  (`in_progress`, [log](docs/reports/017_adoption_baseline_and_priority_selection_progress.md)):
  Stages 0–1 + local Stage 2/3 complete (`f99ce8b`/`9abac53`); the RSS-cap hits were freed blocks kept by the macOS allocator in `ReleaseFast` builds only, fixed in `20f6a5c`; published `ReleaseSafe` binaries never had them, Linux neither; hosted lanes blocked. `AISymphony` `backlogChanged` leads [Idea 015](docs/ideas/015_cross_language_edges.md); [Plan 015](docs/plans/015_optional_jev_ranking_projection.md) Stages 4A-4C (4D blocked; ADR 013 proposed; [Idea 003](docs/ideas/003_graph_decision_model.md)).
- Text fallback duplication stays for compatibility ([Follow-up 010](docs/followups/010_mcp_text_fallback_client_measurement.md) open; [ADR 007](docs/adr/007_text_fallback_migration_flag.md) proposed).
- Move-plus-edit identity needs VCS/IDE move evidence, and storage/persistence remain [SPEC.md](SPEC.md)-owned unresolved areas.
- Keep frontend coverage tied to stated risk in the [capability matrix](docs/spec/capability_matrix.md), never as broad language-support claims; remove the inert `scripts/git-hooks/pre-push` `code-context.md` block once replaced.

## Current Evidence Pointers

- Each plan's history lives in its progress log under [docs/reports/](docs/reports/),
  the change list per version in [CHANGELOG.md](CHANGELOG.md), and release notes
  in [docs/releases/](docs/releases/) (current: [v0.3.0](docs/releases/v0.3.0.md)).
- Active follow-ups: [docs/followups/README.md](docs/followups/README.md).
- Product direction: [docs/design/001_project_roadmap.md](docs/design/001_project_roadmap.md),
  [docs/design/002_product_adoption_strategy.md](docs/design/002_product_adoption_strategy.md).
