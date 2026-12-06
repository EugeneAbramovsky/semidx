# Clojure Closed-Root Alias Fixture (Plan 034 Stage 2)

Three-file oracle for
[ADR 028](../../docs/adr/028_clojure_aliased_calls_within_a_closed_source_root.md),
owned by [Plan 034](../../docs/plans/034_cross_file_call_paths_for_all_preview_languages.md)
and recorded in its
[progress log](../../docs/reports/034_cross_file_call_paths_for_all_preview_languages_progress.md).

## Layout

This directory is one source root, passed as `--root fixtures/clojure-cross-file
--clojure-closed-root .`:

- `demo/caller.clj` — `demo.caller/run` calls `(p/value x)` through
  `(:require [demo.provider :as p])`.
- `demo/provider.clj` — `demo.provider/value`, line 2, the target the alias
  selects.
- `demo/other.clj` — `demo.other/value`, a same-name decoy in a second
  namespace.

## Compilation Assumptions

The directory is the only project source entry on the classpath. The other
entries are the Clojure runtime and its two dependencies; there are no `.cljc`
or AOT resources, no generated sources, and no custom loading.

## Oracle

Clojure 1.12.6 on OpenJDK 25.0.4.1, offline, from the local Maven repository
(`clojure-1.12.6.jar` SHA-256
`21b578db389a8e74b286ce79c4a7f86ec641e26d88b12f18d69030916b0e18ca`,
`spec.alpha` 0.5.238, `core.specs.alpha` 0.4.74, as the Clojure pom pins
them). The parser is the separate tree-sitter-clojure pin in
[`setup-tree-sitter-grammars.sh`](../../scripts/setup-tree-sitter-grammars.sh).

```sh
M=~/.m2/repository/org/clojure
CP=$M/clojure/1.12.6/clojure-1.12.6.jar:$M/spec.alpha/0.5.238/spec.alpha-0.5.238.jar:$M/core.specs.alpha/0.4.74/core.specs.alpha-0.4.74.jar
java -cp "$CP:fixtures/clojure-cross-file" clojure.main -e \
  "(require 'demo.caller)
   (let [m (meta (ns-resolve 'demo.caller 'p/value))] (println (:file m) (:line m) (:private m) (:arglists m)))
   (println (demo.caller/run 1))"
```

| Run, each in a fresh JVM on a copy | Result |
| --- | --- |
| As committed | `demo/provider.clj 2 nil ([x])`, then `provider:1` |
| `demo/provider.clj` with `defn-` | `Syntax error (IllegalStateException) compiling p/value at (demo/caller.clj:4:3). var: #'demo.provider/value is not public` |
| `demo/caller.clj` requiring `[demo.other :as p]` | `demo/other.clj 2`, then `other:1` |
| An added `demo/impostor.clj` declaring `(ns demo.provider)` with its own `value`, loaded after the caller (REPL on the same runtime) | `p/value` then resolves to `demo/impostor.clj` line 2 and returns `impostor:1`, so semidx leaves the call unresolved while such a unit exists |

`zig build test` needs none of this: its Clojure tests use the same shapes
with the parser alone.
