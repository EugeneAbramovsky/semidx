# semidx

**Your coding agent guesses who calls what. semidx shows it the call path, file
and line, and says so when it can't prove one.**

semidx is a local MCP server. It works with Antigravity, Claude Code, Codex,
Cursor, and any other agent that runs local MCP servers. It reads your repository
into a semantic code graph and answers one question well: can this function reach
that one, and through which calls?

[Quick start](#quick-start) · [When it pays off](#when-it-pays-off) ·
[Tell your agent](#tell-your-agent) · [Languages](#languages) ·
[Limits](#know-the-limits) · [MCP reference](docs/mcp/local_preview.md)

## See The Difference

You are about to change `setSnapshot` in
[Apache Dubbo](https://github.com/apache/dubbo). Which `route` method leads to
it? The repository declares 14 methods with that name, and a text search finds
them all.

semidx finds the one with a path it can prove:

```text
SingleRouterChain.route  →  RouterSnapshotSwitcher.setSnapshot     found, 3 calls

  1  route              →  routeAndPrint        SingleRouterChain.java:150
  2  routeAndPrint      →  logRouterSnapshot    SingleRouterChain.java:158
  3  logRouterSnapshot  →  setSnapshot          SingleRouterChain.java:289
```

When it can't prove a path, it doesn't make one up. It points at the line to
read next:

```text
RouterChain.route  →  RouterSnapshotSwitcher.setSnapshot           no path proven

  unresolved call    .route                     RouterChain.java:121
  reason             the receiver's type could not be resolved
```

These are real answers for Dubbo at `df9c5e1`, laid out for reading.
[How the search works](docs/mcp/local_preview.md#call-paths)

## Quick Start

You need macOS 15 or later on Apple silicon, or Linux on x86-64 or arm64.

**1. Install semidx.**

```sh
brew install eugeneabramovsky/tap/semidx
```

**2. Connect your agent.**

Antigravity (applies to every workspace you open):

```sh
agy mcp add semidx "$(command -v semidx-mcp)"
```

Claude Code (run from the root of the repository to index):

```sh
claude mcp add semidx -- "$(command -v semidx-mcp)" --root "$PWD"
```

Codex (run from the root of the repository to index):

```sh
codex mcp add semidx -- "$(command -v semidx-mcp)" --root "$PWD"
```

Cursor and other clients take a [short JSON entry](#connect-any-mcp-client).

**3. Ask.** Start your agent in that repository and name two functions of your
own:

> Use semidx to trace the calls from `handleInvoice` to `parseCurrency`, and
> show the file and line of each step.

An agent does not always think of a new tool by itself. A
[few lines in its instructions](#tell-your-agent) help.

Prefer npm? `npm install -g semidx` (Node.js 18 or later) installs the same
binary. Archives with checksums are on the
[releases page](https://github.com/EugeneAbramovsky/semidx/releases). On Intel
Macs and Windows, [build from source](#build-from-source).

## Why Use It

- **Every step has an address.** You get the file and line of each call, so you
  can check the answer instead of trusting it.
- **"I don't know" is an answer.** Proven calls and unresolved ones are never
  mixed. A matching name is not treated as a call, and a call in code semidx did
  not analyze is listed with its line instead of being left out.
- **No answers from old code.** If files changed since the last sync, semidx
  refuses to answer until the graph is updated.
- **Your code stays local.** The server needs no account, API key, or
  embeddings, and makes no network connections by default. Its results carry
  names, paths, and line numbers, not source text. Your MCP client may still
  send those results to its model.
- **Small and quick to start.** One native binary: a 2.7 MB download, 17 MB on
  disk, nothing else to install. Dubbo's 4,050 Java files were ready in about
  five seconds on an Apple M4.

## When It Pays Off

Ask who calls a method, and a text search returns every line with that name. How
much your agent has to read depends on how many files define it. Median length of
the answer in characters, for methods of Dubbo:

| Files that define the name | Share of methods | Text search | semidx |
| --- | ---: | ---: | ---: |
| 1 | 28% | **386** | 1,436 |
| 2 to 5 | 31% | **1,362** | 1,759 |
| 6 to 20 | 24% | 8,646 | **4,177** |
| more than 20 | 17% | 56,058 | **21,860** |

So: for a name that exists once, search the text. For `get`, `run`, `route`, or
`build`, ask semidx. The table counts text, not mistakes: it does not show that an
agent answers better.
[How it was measured](docs/mcp/local_preview.md#what-an-answer-costs)

Look elsewhere if:

- your code is in a language [not listed below](#languages). Go, Rust, C#, C++,
  and plain JavaScript are not read at all;
- the names in your project are mostly unique, or it fits into a few files. Text
  search is enough;
- most calls are decided at run time, by reflection, dependency injection, or
  callbacks. You would get many unresolved calls and few paths;
- the repository has more than 20,000 source files. semidx indexes the first
  20,000 and reports the rest as left out.

## Tell Your Agent

Copy this into the `AGENTS.md` or `CLAUDE.md` of your project:

```markdown
## Using semidx

Use semidx to learn how code is connected:

- who calls or uses something: `semidx_references`
- what a change may break: `semidx_impact`
- whether one function leads to another: `semidx_call_path`
- where a name is defined: `semidx_find_definitions`

Use text search for strings, comments, settings, and languages
`semidx_health` does not list. It is also enough for a distinctive name that
is probably defined only once.

### Workflow

- Call `semidx_sync` before the first query and after every edit.
- Pass `name` and `path`. If you do not know the path, pass the name alone:
  when several files define it, you get candidates to choose from.
- Answers give `path:line`, not code. Read the lines you need.
- Calls from tests are counted, not listed. Pass `tests: "include"` to
  `semidx_references` before you refactor.

### Reading an answer about callers

- `relationships`: proven calls and references.
- `unresolved_mentions`: the name is used here, but its target is not known.
- `unanalyzed_calls`: a call by this name in code semidx does not analyze,
  such as a constructor or a field initializer. Open the line.

An empty `relationships` does not mean "unused". Before you remove or rename
anything, check the other two lists and search the text.
```

## Updating

`brew upgrade semidx` or `npm install -g semidx@latest` installs a new release;
`brew outdated` and `npm outdated -g` show whether there is one, and the
GitHub page can notify you of releases (Watch, then Custom, then Releases).

semidx itself never goes online. A server that is already running keeps the old
version until the agent restarts it, and says so: `semidx_health` and
`semidx_sync` report that a different `semidx-mcp` is installed. A release
build also reminds you, in `semidx_health`, to look for a newer release once it
is 90 days old (`--update-reminder-days` changes that, and `0` turns it off).
After `pnpm update`, restart the agent yourself: pnpm keeps each version under
its own path, so the running server cannot see the change.

## Languages

Eight languages are built in. The
[score](docs/spec/capability_matrix.md#call-coverage-scores) is not a share of
calls: it adds up to two points for each of five abilities, which are finding
definitions, following calls within a file, following them across files, choosing
among functions of one name, and knowing the project layout. Each language name
links to its exact scope and limits.

| Language | Abilities, points of 10 | What works |
| --- | --- | --- |
| [Java](docs/spec/capability_matrix.md#java) | **8/10** | Selected static and typed-receiver calls within Java source-root visibility |
| [Kotlin](docs/spec/capability_matrix.md#kotlin) | **4/10** default, **7/10** opt-in | Selected same-type calls and, with `--kotlin-closed-root`, selected zero-argument top-level and typed-parameter calls |
| [Swift](docs/spec/capability_matrix.md#swift) | **6/10** | Selected calls across files and extensions of one type within a conventional SwiftPM target |
| [Python](docs/spec/capability_matrix.md#python) | **7/10** | Local and imported function and class calls within indexed modules and packages |
| [Zig](docs/spec/capability_matrix.md#zig) | **7/10** | Local bare calls, calls through relative `@import` aliases, and calls to struct functions by struct name or on a parameter with an explicit struct type |
| [Clojure](docs/spec/capability_matrix.md#clojure) | **3/10** default, **6/10** opt-in | Selected same-file calls and, with `--clojure-closed-root`, direct calls through explicit `:require` aliases |
| [Elixir](docs/spec/capability_matrix.md#elixir) | **9/10** | Local, imported, delegated, and remote calls with arity-aware resolution in covered Mix scopes |
| [TypeScript](docs/spec/capability_matrix.md#typescript) | **5/10** | Same-file bare calls and explicit relative ES-import calls across `.ts` and `.tsx` modules |

## Know The Limits

- **It proves less than exists.** Dynamic dispatch, reflection, callbacks, and
  many typed calls stay unresolved. "No path proven" does not mean "safe to
  change".
- **A path is not a trace.** It shows calls written in the source, not what ran.
- **It is not a search engine.** semidx looks definitions up by exact name. Keep
  your text search for everything else.
- **The graph lives in memory.** It is rebuilt at every start, and files are not
  watched. On an Apple M4, Dubbo's 4,050 files take 5 seconds and 330 MB, and
  Hadoop's 12,900 files take about 48 seconds and 1.5 GB.
- **It stops at 20,000 source files.** What does not fit is reported, not indexed.
  `--exclude <dir>` leaves out generated copies; `.gitignore` is not read.
- **The interface is young.** Tool names and result fields may change between
  releases.

See the [changelog](CHANGELOG.md) for what changed in each release.

## Connect Any MCP Client

Any client that starts local stdio servers can run semidx. Many read an
`mcpServers` map like this one; in Cursor it goes into `.cursor/mcp.json` in your
repository. Use the absolute path that `command -v semidx-mcp` prints:

```json
{
  "mcpServers": {
    "semidx": {
      "type": "stdio",
      "command": "/opt/homebrew/bin/semidx-mcp",
      "args": ["--root", "/path/to/your/repository"]
    }
  }
}
```

One server indexes one repository. `agy mcp add` writes to
`~/.gemini/config/mcp_config.json` for all projects, and Antigravity starts the
server in the open workspace, so leaving `--root` off lets one entry serve
every workspace; put workspace-specific options in `.agents/mcp_config.json`
(trusted workspaces). The Claude Code command applies only to the repository you
ran it in. Codex saves its entry for all projects, so give each repository its
own server name, or use `.codex/config.toml` in a trusted project.

A good first session follows this loop:

1. `semidx_sync` first, and again after every edit. Wait for it to finish before
   the next call.
2. `semidx_outline`, then `semidx_repo_map` with a `path_prefix`, to find your
   way around.
3. `semidx_find_definitions` to get the exact definition you mean.
4. `semidx_call_path` between two definitions, or `semidx_context` and
   `semidx_references` around one.

`semidx_health` reports languages, parsers, and diagnostics when something looks
off. The [MCP reference](docs/mcp/local_preview.md) covers every tool, option,
and result field.

## Build From Source

semidx targets the exact [Zig](https://ziglang.org) version in
[`.zigversion`](.zigversion).

The parser-free shared core can be checked without grammar setup:

```sh
./scripts/check-zig-version.sh
zig build test-core
```

The full build also needs the pinned tree-sitter sources. The setup script
downloads them once. Builds and index runs use only these local inputs.

```sh
./scripts/setup-tree-sitter-grammars.sh
zig build test
zig build run -- fixtures/vertical-slice/java/Greeter.java
```

`zig build` reports missing prerequisites and the flags that point at custom
locations, including `-Dgrammars-dir=` and `-Dtree-sitter-prefix=`.

To use a source build from an MCP client, run `zig build` and register
`zig-out/bin/semidx-mcp` from your checkout as the command (`scripts/semidx-mcp.sh`
runs the installed release by default and uses `zig-out/bin/semidx-mcp` only
with `--dev` when indexing the `semidx` checkout itself).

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

**You were given semidx as a tool.** The server's own instructions tell you when to
call it, and [Tell your agent](#tell-your-agent) has the short form. What an answer
about callers costs: about 1,400 characters for a name one file defines, 4,000 for
a name six to twenty files define, and at most 32,000 unless you raise
`max_response_bytes`. A name alone, defined in several
files, returns the candidates: repeat the call with a path. Do not infer that
nothing calls a function because `relationships` is empty.

**You are working on semidx itself.** Start with:

- [RULES.md](RULES.md) for repository instructions and source-of-truth routing;
- [MEMORY.md](MEMORY.md) for current implementation reality, known gaps, and
  near-term priorities;
- [docs/mcp/local_preview.md](docs/mcp/local_preview.md) for MCP tool behavior;
- [docs/spec/capability_matrix.md](docs/spec/capability_matrix.md) before
  making language-support claims;
- [docs/design/001_project_roadmap.md](docs/design/001_project_roadmap.md) for
  current direction.

Either way, do not infer relationships from names, grep hits, or unresolved
designators. semidx's useful difference is not that it knows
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
