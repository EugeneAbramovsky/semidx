# Backlog

For the current queues, run `./scripts/docs-active.sh` from the repository root.
The command lists unfinished plans, proposed ADRs, open follow-ups, and ideas.
See [current priorities](../MEMORY.md#near-term-priorities) and the
[proposed order after Plan 037](#after-plan-037).

| Looking for | Open |
| --- | --- |
| A stage to resume | [Implementation plans](plans/) and each plan's progress log |
| A confirmed gap or deferred fix | [Follow-up register](followups/README.md) |
| A hypothesis to evaluate | [Research ideas](ideas/) |
| A decision to review | [ADR register](adr/README.md) |

## After Plan 037

The public installation and README quick start are verified.
[Plan 038](plans/038_zig_container_and_typed_receiver_calls.md) and
[Plan 039](plans/039_minimal_typescript_frontend.md) are complete.

Other work after Plan 037:

1. **Prove one workflow in real use.** Use the installed preview to explain the
   impact of a change in an application repository. Start
   [Plan 017 Stage 0](plans/017_adoption_baseline_and_priority_selection.md#stage-0-establish-an-executable-experiment)
   and prepare the paired Petclinic and Dubbo tasks. Compare answer correctness,
   manual file reads, time, and token use on the same tasks with and without semidx.
2. **Improve discovery and verification in parallel.** Expose the configured
   Kotlin and Clojure roots, their effective state, and blockers in full MCP
   health. Run the test baseline and GitHub Actions work from Plan 033 Stages 0
   and 1. [MCP discovery requirement](../SPEC.md#mcp-capability-discovery) ·
   [Plan 033](plans/033_test_suite_reliability.md#stage-0-establish-the-execution-baseline)
3. **Choose further expansions from the evidence.** Linux and Windows
   installation were chosen without waiting for that evidence; Linux shipped in
   `0.2.0` ([Plan 041](plans/041_linux_distribution.md)), and Windows follows
   ([Plan 042](plans/042_windows_distribution.md)). Prioritize correctness and
   incremental fixes across languages. Extend coverage beyond Plan 038 when
   the same language rule repeatedly blocks useful call paths.
   If Clojure work is the priority, begin with existing nREPL attachment, file
   loading, and a focused test. That work can start after ADR 029 is accepted.
   Plan 035 packaging uses the shared installer in Plan 036 Stage 2.
   [Plan 035](plans/035_clojure_development_tools_and_optional_packages.md) ·
   [Plan 036](plans/036_on_demand_language_analyzer_packages.md)

## Entry Points

- **Windows.** [Plan 042](plans/042_windows_distribution.md) reuses the packages of [Plan 041](plans/041_linux_distribution.md) (completed), which published `0.2.0` for Linux x86-64 and arm64.
- **Release 0.1.0.** [Plan 040](plans/040_release_0_1_0.md) (completed) published it through GitHub, Homebrew, npm and the MCP Registry.
- **First installable MCP preview.** [Plan 037](plans/037_first_installable_mcp_preview.md) published `0.1.0-preview.5` for macOS arm64 through GitHub, npm and Homebrew and put the verified quick start at the top of README.
- **Cross-file coverage.** [Plan 034](plans/034_cross_file_call_paths_for_all_preview_languages.md) qualified one exact call path across files for each preview language. [Follow-up 030](followups/030_kotlin_closed_root_skipped_directories.md) tracks omitted directories in Kotlin closed roots.
- **Zig impact analysis.** [Plan 038](plans/038_zig_container_and_typed_receiver_calls.md) (completed) resolved the container and typed receiver cases from [Follow-up 006](followups/006_zig_cross_unit_and_member_calls.md), with a real-source MCP replay and an exact-path provider recovery test.
- **Clojure development tools.** [Plan 035](plans/035_clojure_development_tools_and_optional_packages.md) covers REPL reuse and launch, focused tests, and optional runtime and tool packages. [ADR 029](adr/029_clojure_tools_with_optional_local_packages.md) is proposed.
- **On-demand language support.** [Plan 036](plans/036_on_demand_language_analyzer_packages.md) covers detecting languages, offering missing analyzer packages, and activating installed analyzers on sync. [ADR 030](adr/030_on_demand_language_packages.md) is proposed.
- **Minimal TypeScript frontend (and SQL deferral).** [Plan 039](plans/039_minimal_typescript_frontend.md) (completed; [progress log](reports/039_minimal_typescript_frontend_progress.md)) shipped `.ts`/`.tsx` definitions, same-file bare value calls, simple type references, and explicit relative ES-import calls with `.js`/`.jsx`/`.d.ts` sibling guards and exact-path `Upkeep` hints under accepted [ADR 032](adr/032_add_minimal_typescript_frontend.md). Standalone `.sql` indexing remains deferred to [Idea 015](ideas/015_cross_language_edges.md) until cross-language schema and host-query boundaries are designed.
- **Kotlin application work.** Start with [Plan 026's progress log](reports/026_kotlin_cross_file_symbols_within_explicit_jvm_roots_progress.md) for stage acceptance and [Follow-up 024](followups/024_kotlin_package_and_receiver_coverage.md) for remaining language gaps. [Idea 010](ideas/010_kotlin_compiler_evidence_on_application_tasks.md) proposes comparing local compiler evidence with native semidx on actual application tasks.
- **Impact analysis.** [Plan 032](plans/032_bounded_call_paths_for_impact_analysis.md) covers established call paths. [Follow-up 029](followups/029_potential_impact_through_dynamic_dispatch.md) tracks possible runtime dispatch targets.
- **Adoption and reliability.** [Plan 017](plans/017_adoption_baseline_and_priority_selection.md) owns the paired adoption baseline. [Follow-up 028](followups/028_java_new_package_refresh_allocation_failure.md) tracks the Java sync recovery crash.
