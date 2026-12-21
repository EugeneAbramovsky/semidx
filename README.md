# semidx

**Follow the call path before you change the code.**

semidx keeps a local semantic graph of your repository's definitions and calls,
and tells your coding agent which calls it established as facts and which it
could not resolve.

## Quick Start

On macOS 15 or later with Apple silicon, run these two commands from the root
of the repository you want to index:

```sh
brew install eugeneabramovsky/tap/semidx
claude mcp add --transport stdio --scope local semidx -- "$(command -v semidx-mcp)" --root "$PWD"
```

Then start Claude Code in that repository and ask:

> Use semidx to trace the calls from `handleInvoice` to `parseCurrency`, and
> show the file and line of each step.

A real result: `semidx_call_path` between two methods of
[apache/dubbo](https://github.com/apache/dubbo) at `df9c5e1` returns three
steps.

| Step | Call | Call site |
| --- | --- | --- |
| 1 | `SingleRouterChain.route` → `routeAndPrint` | `SingleRouterChain.java:150` |
| 2 | `routeAndPrint` → `logRouterSnapshot` | `SingleRouterChain.java:158` |
| 3 | `logRouterSnapshot` → `RouterSnapshotSwitcher.setSnapshot` | `SingleRouterChain.java:289` |

Each step is a call semidx established from the source, not a name match. When
no such chain exists, semidx says so instead of guessing, and may point at an
unresolved call it reached. See [Call Paths](docs/mcp/local_preview.md#call-paths)
for how the search works and where this example comes from.

Other ways to install the same binary: `npm install -g semidx@preview`, or the
archive from the
[v0.1.0-preview.5 release](https://github.com/EugeneAbramovsky/semidx/releases/tag/v0.1.0-preview.5).
On other platforms, [build from source](#build-from-source).

## Language Coverage

Eight bundled languages, each with its own scope. The
[call coverage score](docs/spec/capability_matrix.md#call-coverage-scores)
summarizes five capabilities for navigating calls. Language links give the
exact scope, limitations, and evidence.

| Language | Call coverage /10 | What works |
| --- | --- | --- |
| [Java](docs/spec/capability_matrix.md#java) | **8/10** | Selected static and typed-receiver calls within Java source-root visibility |
| [Kotlin](docs/spec/capability_matrix.md#kotlin) | **4/10** default, **7/10** opt-in | Selected same-type calls and, with `--kotlin-closed-root`, selected zero-argument top-level and typed-parameter calls |
| [Swift](docs/spec/capability_matrix.md#swift) | **6/10** | Selected calls across files and extensions of one type within a conventional SwiftPM target |
| [Python](docs/spec/capability_matrix.md#python) | **7/10** | Local and imported function and class calls within indexed modules and packages |
| [Zig](docs/spec/capability_matrix.md#zig) | **7/10** | Local bare calls, calls through relative `@import` aliases, and calls to struct functions by struct name or on a parameter with an explicit struct type |
| [Clojure](docs/spec/capability_matrix.md#clojure) | **3/10** default, **6/10** opt-in | Selected same-file calls and, with `--clojure-closed-root`, direct calls through explicit `:require` aliases |
| [Elixir](docs/spec/capability_matrix.md#elixir) | **9/10** | Local, imported, delegated, and remote calls with arity-aware resolution in covered Mix scopes |
| [TypeScript](docs/spec/capability_matrix.md#typescript) | **5/10** | Same-file bare calls and explicit relative ES-import calls across `.ts` and `.tsx` modules |

## What It Helps With

Think of it as local semantic code indexing for AI agent code search and impact
analysis, with provenance attached to every answer that matters.

The graph is the product. Text search, vector embeddings, RAG, MCP, editor
features, and impact analysis are consumers of the graph, not substitutes for
it. If semidx reports a relationship as a fact, that relationship was
established by source ingestion, a language frontend, or exact graph resolution.
If it cannot prove something, it keeps the answer unresolved, unsupported,
stale, unavailable, or approximate instead of dressing a guess as knowledge.

semidx is aimed at developers who use coding agents on real repositories and
want local, bounded, source-aware context:

- map files and top-level definitions before broad manual exploration;
- find where a named definition is introduced;
- inspect calls, references, and nearby graph context around a target;
- distinguish facts from unresolved designators and unsupported constructs;
- refresh after edits so an agent stops relying on stale context;
- keep source text out of MCP results by default.

The first promise is not complete language understanding. The first promise is
honest semantic context that is local, queryable, and explicit about its limits.

## Current Preview

semidx is a local MCP stdio preview called `semidx-mcp`, prebuilt for macOS 15
or later on Apple silicon and buildable from source elsewhere.

This preview does not publish a stable semantic contract, broad language-support
promise, remote service, persistence, file watching, or source-text output by
default.

See the [v0.1.0-preview.5 release notes](docs/releases/v0.1.0-preview.5.md) for
what changed, the published digests, and the known limits.

## Build From Source

semidx targets the exact [Zig](https://ziglang.org) version in
[`.zigversion`](.zigversion).

The parser-free shared core can be checked without grammar setup:

```sh
./scripts/check-zig-version.sh
zig build test-core
```

The full preview also needs pinned tree-sitter grammar sources and a local
tree-sitter runtime that provides `tree_sitter/api.h` and `libtree-sitter.a`.
The setup script prepares the pinned grammars and C-header translator.
Builds and index runs use local inputs.

```sh
./scripts/setup-tree-sitter-grammars.sh
zig build test
zig build run -- fixtures/vertical-slice/java/Greeter.java
```

`zig build` reports missing prerequisites and the flags that point at custom
locations, including `-Dgrammars-dir=` and `-Dtree-sitter-prefix=`.

## Use It From An MCP Client

Any stdio MCP client can start the installed `semidx-mcp` with
`--root <repository>`. From a source build, build the preview server:

```sh
./scripts/setup-tree-sitter-grammars.sh
./scripts/check-zig-version.sh
zig build
zig-out/bin/semidx-mcp --version
```

Register the installed `semidx-mcp`, or the stable launcher of a source build,
with your MCP client using absolute paths:

```json
{
  "mcpServers": {
    "semidx": {
      "type": "stdio",
      "command": "/path/to/semidx/scripts/semidx-mcp.sh",
      "args": ["--root", "/path/to/your/repository"]
    }
  }
}
```

`--root` names the local repository you want the agent to inspect. It does not
have to be the semidx checkout. One built semidx binary can serve many local
repositories by registering one MCP server per root.

For a first agent session, use this habit loop:

1. `semidx_sync` first, every session and after every edit: it confirms (or
   makes true) that the published snapshot matches the working copy before
   anything else answers from it.
2. `semidx_health`, only when a diagnostic summary is useful, to check the
   root, snapshot revision, languages, parsers, and diagnostics.
3. `semidx_outline` to see which directories and files hold units,
   definitions, and diagnostics, without listing every definition.
4. `semidx_repo_map` with a `path_prefix` to orient by files and top-level
   definitions in the part that matters.
5. `semidx_find_definitions` before opening likely definition files.
6. `semidx_references` or `semidx_context` before editing a target.
7. `semidx_sync` again after edits, before trusting later graph answers.

`semidx_sync` and the calls after it are dependent, not independent: never run
them in parallel. A graph-reading call made without a prior sync still fails
closed on a stale working copy rather than answering from it; syncing first
just means finding that out immediately instead of from a tool error.

By default MCP results contain graph values only: paths, ranges, entity names,
ids, relationships, resolution, freshness, producers, and diagnostics. semidx
itself opens no network connection and returns no source text unless the server
is started with the explicit `--allow-evidence-text` opt-in. A hosted MCP client
may still send tool results to its service; semidx cannot control what the
client does after receiving them.

The full MCP reference is in [docs/mcp/local_preview.md](docs/mcp/local_preview.md).

## How semidx Thinks

The architectural center is deliberately small:

- **nodes are entities, not chunks**;
- **facts, unresolved assertions, and approximate assertions stay distinct**;
- **semantic identity should survive edits when correspondence is established**;
- **the graph is incrementally maintained and published as consistent
  snapshots**;
- **language frontends preserve language meaning instead of flattening it for a
  consumer**;
- **local operation is required**.

That identity is frozen in
[ARCHITECTURE_CONSTITUTION.md](ARCHITECTURE_CONSTITUTION.md), ratified on
2026-09-13. The rationale is in
[ARCHITECTURE_RATIONALE.md](ARCHITECTURE_RATIONALE.md). Changing requirements
live in [SPEC.md](SPEC.md), shared-core candidates live in [CORE.md](CORE.md),
and verification scenario families live in [CONFORMANCE.md](CONFORMANCE.md).

## For Agents

If you are an AI agent reading this repository, start with:

- [RULES.md](RULES.md) for repository instructions and source-of-truth routing;
- [MEMORY.md](MEMORY.md) for current implementation reality, known gaps, and
  near-term priorities;
- [docs/mcp/local_preview.md](docs/mcp/local_preview.md) for MCP tool behavior;
- [docs/spec/capability_matrix.md](docs/spec/capability_matrix.md) before
  making language-support claims;
- [docs/design/001_project_roadmap.md](docs/design/001_project_roadmap.md) for
  current direction.

Do not infer unsupported semantic relationships from names, grep hits, or
unresolved designators. semidx's useful difference is not that it knows
everything; it is that it says how each answer was produced and how far that
answer was resolved.

## Documentation Map

| Document | Use it for |
| --- | --- |
| [ARCHITECTURE_CONSTITUTION.md](ARCHITECTURE_CONSTITUTION.md) | Frozen product identity and architectural constraints |
| [ARCHITECTURE_RATIONALE.md](ARCHITECTURE_RATIONALE.md) | Why those constraints exist |
| [SPEC.md](SPEC.md) | Changing requirements and semantic contract lifecycle |
| [CORE.md](CORE.md) | Shared-core roster candidates and admission evidence |
| [CONFORMANCE.md](CONFORMANCE.md) | Verification scenario families |
| [MEMORY.md](MEMORY.md) | Current reality, gaps, risks, and priorities |
| [docs/BACKLOG.md](docs/BACKLOG.md) | Open plans, follow-ups, and research ideas |
| [docs/mcp/local_preview.md](docs/mcp/local_preview.md) | Building and using the local MCP preview |
| [docs/spec/capability_matrix.md](docs/spec/capability_matrix.md) | Current preview coverage and limitations |

## License

Apache License 2.0. See [LICENSE](LICENSE).
