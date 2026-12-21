#!/bin/sh
# Build and package one macOS arm64 release of semidx-mcp.
#
# Usage: scripts/package-release.sh [--commit <rev>] [--out <dir>]
#
# The build reads only the committed tree of <rev> (default HEAD), exported
# with `git archive`, so uncommitted files cannot reach the artifact. Parser
# inputs are the local pinned grammar checkouts and the tree-sitter runtime
# prefix, as for any build (ADR 002); nothing is fetched.
#
# Environment:
#   SEMIDX_TREE_SITTER_GRAMMARS_DIR  grammar checkouts (default: <repo>/.tree-sitter-grammars)
#   SEMIDX_TREE_SITTER_PREFIX        tree-sitter runtime prefix (default: /opt/homebrew/opt/tree-sitter)
#
# Output, under <dir> (default: <repo>/dist/<version>):
#   semidx-<version>-macos-arm64.tar.gz         the release archive
#   semidx-<version>-macos-arm64.tar.gz.sha256  its SHA-256, in `shasum` format
#   semidx-<version>.tgz                        the npm package with the same binary
#   semidx.rb                                   the Homebrew formula for the release URL
#   semidx.local.rb                             the same formula reading the local archive
#   server.json                                 the MCP Registry manifest
#   BUILD_INFO.txt                              inputs and digests of this build
#
# Requires git, zig (the exact `.zigversion`), shasum, bsdtar, gzip, otool,
# vtool, lipo, codesign, ar and npm. A missing tool or a mismatched input
# fails the run.

set -eu

repo_url="https://github.com/EugeneAbramovsky/semidx"
registry_name="io.github.EugeneAbramovsky/semidx"
target_triple="aarch64-macos.15.0"
min_macos="15.0"
homebrew_macos="sequoia"

fail() {
    echo "package-release: $*" >&2
    exit 1
}

need() {
    command -v "$1" >/dev/null 2>&1 || fail "required tool not found: $1"
}

for tool in git zig shasum bsdtar gzip otool vtool lipo codesign npm ar; do need "$tool"; done

script_dir=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd -P)
repo_root=$(CDPATH= cd -- "$script_dir/.." && pwd -P)

rev="HEAD"
out_dir=""
while [ $# -gt 0 ]; do
    case "$1" in
        --commit) [ $# -ge 2 ] || fail "--commit needs a revision"; rev=$2; shift 2 ;;
        --out) [ $# -ge 2 ] || fail "--out needs a directory"; out_dir=$2; shift 2 ;;
        -h|--help) sed -n '2,26p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
        *) fail "unknown argument: $1" ;;
    esac
done

commit=$(git -C "$repo_root" rev-parse --verify "$rev^{commit}") || fail "not a commit: $rev"
commit_time=$(git -C "$repo_root" show -s --format=%ct "$commit")

version=$(git -C "$repo_root" show "$commit:build.zig.zon" |
    sed -n 's/^[[:space:]]*\.version = "\([^"]*\)",$/\1/p')
[ -n "$version" ] || fail "no .version in build.zig.zon at $commit"

pinned_zig=$(git -C "$repo_root" show "$commit:.zigversion" | tr -d '[:space:]')
actual_zig=$(zig version)
[ "$pinned_zig" = "$actual_zig" ] || fail "zig $actual_zig does not match .zigversion $pinned_zig at $commit"

grammars_dir=${SEMIDX_TREE_SITTER_GRAMMARS_DIR:-$repo_root/.tree-sitter-grammars}
ts_prefix=${SEMIDX_TREE_SITTER_PREFIX:-/opt/homebrew/opt/tree-sitter}
[ -d "$grammars_dir" ] || fail "grammar directory not found: $grammars_dir (run scripts/setup-tree-sitter-grammars.sh)"
[ -f "$ts_prefix/lib/libtree-sitter.a" ] || fail "no lib/libtree-sitter.a under $ts_prefix"
[ -f "$ts_prefix/LICENSE" ] || fail "no LICENSE under $ts_prefix"
ts_prefix_real=$(CDPATH= cd -- "$ts_prefix" && pwd -P)
ts_version=$(basename "$ts_prefix_real")
zig_license="$(dirname "$(command -v zig)")/LICENSE"
[ -f "$zig_license" ] || fail "no LICENSE next to the zig binary: $zig_license"

[ -n "$out_dir" ] || out_dir="$repo_root/dist/$version"
if [ -e "$out_dir" ] && [ -n "$(ls -A "$out_dir" 2>/dev/null)" ]; then
    fail "output directory is not empty: $out_dir"
fi
mkdir -p "$out_dir"
out_dir=$(CDPATH= cd -- "$out_dir" && pwd -P)

work=$(mktemp -d "${TMPDIR:-/tmp}/semidx-package.XXXXXX")
trap 'rm -rf "$work"' EXIT INT TERM

# --- Parser inputs ---------------------------------------------------------

setup_script="$work/setup-tree-sitter-grammars.sh"
git -C "$repo_root" show "$commit:scripts/setup-tree-sitter-grammars.sh" >"$setup_script"

# The pinned default of one variable in the setup script, such as JAVA_REF.
pinned() {
    sed -n "s/^$1=\"\${[A-Z_]*:-\([^}]*\)}\"\$/\1/p" "$setup_script"
}

grammars="clojure java zig python elixir kotlin swift typescript"
for lang in $grammars; do
    upper=$(echo "$lang" | tr '[:lower:]' '[:upper:]')
    ref=$(pinned "${upper}_REF")
    dir="$grammars_dir/tree-sitter-$lang"
    [ -n "$ref" ] || fail "no pinned ${upper}_REF in the setup script at $commit"
    if [ "$lang" = "typescript" ]; then
        [ -f "$dir/typescript/src/parser.c" ] && [ -f "$dir/tsx/src/parser.c" ] || fail "grammar checkout missing: $dir"
    else
        [ -f "$dir/src/parser.c" ] || fail "grammar checkout missing: $dir"
    fi
    head=$(git -C "$dir" rev-parse HEAD)
    [ "$head" = "$ref" ] || fail "tree-sitter-$lang is at $head, pinned $ref"
    [ -z "$(git -C "$dir" status --porcelain)" ] || fail "tree-sitter-$lang has local changes"
done

# The linked runtime must not require a newer macOS than the release claims.
mkdir "$work/ts-objects"
(cd "$work/ts-objects" && ar x "$ts_prefix/lib/libtree-sitter.a")
ts_minos=$(vtool -show-build "$work"/ts-objects/*.o | sed -n 's/^ *minos //p' | sort -u)
[ "$(echo "$ts_minos" | wc -l | tr -d ' ')" = "1" ] || fail "libtree-sitter.a objects disagree on minos: $ts_minos"
# An empty or malformed value would pass the comparison below.
printf '%s\n' "$ts_minos" | grep -Eq '^[0-9]+(\.[0-9]+){0,2}$' ||
    fail "libtree-sitter.a objects carry no valid minos: '$ts_minos'"
newer=$(printf '%s\n%s\n' "$ts_minos" "$min_macos" | awk -F. '
    NR == 1 { a = $1 * 1000 + $2 } NR == 2 { b = $1 * 1000 + $2 } END { print (a > b) ? "yes" : "no" }')
[ "$newer" = "no" ] || fail "libtree-sitter.a needs macOS $ts_minos, newer than $min_macos"

# --- Build -----------------------------------------------------------------

mkdir "$work/src"
git -C "$repo_root" archive --format=tar "$commit" | (cd "$work/src" && bsdtar -xf -)
(
    cd "$work/src"
    zig build install \
        -Doptimize=ReleaseSafe \
        -Dtarget="$target_triple" \
        -Dgrammars-dir="$grammars_dir" \
        -Dtree-sitter-prefix="$ts_prefix" \
        --prefix "$work/zig-out" \
        --cache-dir "$work/cache"
)
binary="$work/zig-out/bin/semidx-mcp"
[ -x "$binary" ] || fail "build produced no semidx-mcp"

# --- Check the binary ------------------------------------------------------

[ "$(lipo -archs "$binary")" = "arm64" ] || fail "semidx-mcp is not arm64-only: $(lipo -archs "$binary")"
bin_minos=$(vtool -show-build "$binary" | sed -n 's/^ *minos //p')
[ "$bin_minos" = "$min_macos" ] || fail "semidx-mcp minos is $bin_minos, expected $min_macos"
otool -L "$binary" | tail -n +2 | awk '{ print $1 }' >"$work/dylibs"
if grep -v '^/usr/lib/' "$work/dylibs" >/dev/null; then
    fail "semidx-mcp links a library outside /usr/lib: $(grep -v '^/usr/lib/' "$work/dylibs" | tr '\n' ' ')"
fi
codesign --verify "$binary" || fail "semidx-mcp has no valid code signature"
reported=$("$binary" --version)
[ "$reported" = "semidx-mcp $version" ] || fail "semidx-mcp --version reports '$reported', expected 'semidx-mcp $version'"

# --- Notices ---------------------------------------------------------------

notices="$work/THIRD_PARTY_NOTICES.md"
{
    echo "# Third-Party Notices"
    echo
    echo "semidx-mcp $version is licensed under the Apache License 2.0 (see LICENSE)."
    echo "It statically includes the following third-party code."
    echo
    echo "## Zig standard library $actual_zig"
    echo
    echo "Source: https://ziglang.org/"
    echo
    echo '```text'
    cat "$zig_license"
    echo '```'
    echo
    echo "## tree-sitter runtime $ts_version"
    echo
    echo "Source: https://github.com/tree-sitter/tree-sitter"
    echo
    echo '```text'
    cat "$ts_prefix/LICENSE"
    echo '```'
    for lang in $grammars; do
        upper=$(echo "$lang" | tr '[:lower:]' '[:upper:]')
        dir="$grammars_dir/tree-sitter-$lang"
        repo=$(pinned "${upper}_REPO" | sed 's/\.git$//')
        echo
        echo "## tree-sitter-$lang"
        echo
        echo "Source: $repo at commit $(pinned "${upper}_REF")"
        found=no
        for file in LICENSE LICENSE.md LICENSE.txt COPYING COPYING.txt NOTICE; do
            if [ -f "$dir/$file" ]; then
                found=yes
                echo
                echo "### $file"
                echo
                echo '```text'
                cat "$dir/$file"
                echo '```'
            fi
        done
        [ "$found" = "yes" ] || fail "no license file in tree-sitter-$lang"
    done
} >"$notices"

# --- Release archive -------------------------------------------------------

name="semidx-$version-macos-arm64"
archive="$name.tar.gz"
stage="$work/stage/$name"
mkdir -p "$stage/bin"
cp "$binary" "$stage/bin/semidx-mcp"
chmod 0755 "$stage/bin/semidx-mcp"
cp "$work/src/LICENSE" "$stage/LICENSE"
cp "$notices" "$stage/THIRD_PARTY_NOTICES.md"
chmod 0644 "$stage/LICENSE" "$stage/THIRD_PARTY_NOTICES.md"
# Every entry carries the commit time, a fixed owner and a fixed order.
stamp=$(date -r "$commit_time" +%Y%m%d%H%M.%S)
find "$work/stage" -exec touch -h -t "$stamp" {} +
(
    cd "$work/stage"
    COPYFILE_DISABLE=1 bsdtar --format=ustar --uid 0 --gid 0 --uname "" --gname "" \
        --no-xattrs --no-mac-metadata --no-recursion -cf - \
        "$name" "$name/bin" "$name/bin/semidx-mcp" "$name/LICENSE" "$name/THIRD_PARTY_NOTICES.md"
) | gzip -9n >"$out_dir/$archive"
(cd "$out_dir" && shasum -a 256 "$archive" >"$archive.sha256")
archive_sha=$(cut -d' ' -f1 "$out_dir/$archive.sha256")
binary_sha=$(shasum -a 256 "$stage/bin/semidx-mcp" | cut -d' ' -f1)

# --- npm package -----------------------------------------------------------

npm_dir="$work/npm"
mkdir -p "$npm_dir/bin"
cp "$stage/bin/semidx-mcp" "$npm_dir/bin/semidx-mcp"
cp "$stage/LICENSE" "$stage/THIRD_PARTY_NOTICES.md" "$npm_dir/"
cat >"$npm_dir/package.json" <<EOF
{
  "name": "semidx",
  "version": "$version",
  "description": "Stop your coding agent from guessing who calls what. Local MCP server that traces call paths by file and line, and tells you when it can't prove one.",
  "license": "Apache-2.0",
  "homepage": "$repo_url#readme",
  "repository": {
    "type": "git",
    "url": "git+$repo_url.git"
  },
  "bugs": {
    "url": "$repo_url/issues"
  },
  "keywords": ["mcp", "mcp-server", "model-context-protocol", "claude-code", "codex", "antigravity", "ai-agents", "coding-agents", "ai-coding", "code-graph", "call-graph", "code-intelligence", "code-navigation", "code-analysis", "static-analysis", "tree-sitter", "local-first", "developer-tools"],
  "mcpName": "$registry_name",
  "bin": {
    "semidx-mcp": "bin/semidx-mcp"
  },
  "files": ["bin/semidx-mcp", "LICENSE", "THIRD_PARTY_NOTICES.md", "README.md"],
  "os": ["darwin"],
  "cpu": ["arm64"],
  "publishConfig": {
    "access": "public",
    "tag": "latest"
  }
}
EOF
cat >"$npm_dir/README.md" <<EOF
# semidx

**Your coding agent guesses who calls what. semidx shows it the call path, file
and line, and says so when it can't prove one.**

semidx is a local MCP server. It works with Antigravity, Claude Code, Codex,
Cursor, and any other agent that runs local MCP servers.

A real answer, from Apache Dubbo, which declares 14 methods named \`route\`:

\`\`\`text
SingleRouterChain.route  →  RouterSnapshotSwitcher.setSnapshot     found, 3 calls

  1  route              →  routeAndPrint        SingleRouterChain.java:150
  2  routeAndPrint      →  logRouterSnapshot    SingleRouterChain.java:158
  3  logRouterSnapshot  →  setSnapshot          SingleRouterChain.java:289
\`\`\`

When no path can be proven, semidx says so instead of guessing.

## Quick Start

You need a Mac with Apple silicon and macOS 15 or later. npm refuses the package
on other platforms.

\`\`\`sh
npm install -g semidx
\`\`\`

Connect your agent. Run its command from the root of the repository you want to
index.

Antigravity:

\`\`\`sh
agy mcp add semidx -- "\$(command -v semidx-mcp)" --root "\$PWD"
\`\`\`

Claude Code:

\`\`\`sh
claude mcp add semidx -- "\$(command -v semidx-mcp)" --root "\$PWD"
\`\`\`

Codex:

\`\`\`sh
codex mcp add semidx -- "\$(command -v semidx-mcp)" --root "\$PWD"
\`\`\`

Cursor and other clients take a
[short JSON entry]($repo_url#connect-any-mcp-client).

Start your agent in that repository and name two functions of your own:

> Use semidx to trace the calls from \`handleInvoice\` to \`parseCurrency\`, and
> show the file and line of each step.

Languages: Java, Kotlin, Swift, Python, Zig, Clojure, Elixir, and TypeScript,
each with its own [scope and limits]($repo_url/blob/v$version/docs/spec/capability_matrix.md).

This package installs the native \`semidx-mcp\` $version binary. The server needs
no account or API key, and by default makes no network connections and returns
no source text. Read more in the [project README]($repo_url#readme) and the
[release notes]($repo_url/releases/tag/v$version).
EOF
npm pack "$npm_dir" --ignore-scripts --pack-destination "$out_dir" >"$work/npm-pack.log" 2>&1 ||
    { cat "$work/npm-pack.log" >&2; fail "npm pack failed"; }
npm_tgz="semidx-$version.tgz"
[ -f "$out_dir/$npm_tgz" ] || fail "npm pack did not produce $npm_tgz"
mkdir "$work/npm-check"
bsdtar -xzf "$out_dir/$npm_tgz" -C "$work/npm-check"
npm_binary_sha=$(shasum -a 256 "$work/npm-check/package/bin/semidx-mcp" | cut -d' ' -f1)
[ "$npm_binary_sha" = "$binary_sha" ] || fail "npm package binary differs from the archive binary"
npm_sha=$(shasum -a 256 "$out_dir/$npm_tgz" | cut -d' ' -f1)

# --- Homebrew formula ------------------------------------------------------

write_formula() {
    cat <<EOF
class Semidx < Formula
  desc "Local MCP server that traces call paths by file and line for coding agents"
  homepage "$repo_url"
  url "$1"
  version "$version"
  sha256 "$archive_sha"
  license "Apache-2.0"

  depends_on arch: :arm64
  depends_on macos: :$homebrew_macos

  def install
    bin.install "bin/semidx-mcp"
    doc.install "THIRD_PARTY_NOTICES.md"
  end

  test do
    assert_equal "semidx-mcp #{version}\n", shell_output("#{bin}/semidx-mcp --version")
  end
end
EOF
}
write_formula "$repo_url/releases/download/v$version/$archive" >"$out_dir/semidx.rb"
write_formula "file://$out_dir/$archive" >"$out_dir/semidx.local.rb"

# --- MCP Registry manifest -------------------------------------------------

cat >"$out_dir/server.json" <<EOF
{
  "\$schema": "https://static.modelcontextprotocol.io/schemas/2025-12-11/server.schema.json",
  "name": "$registry_name",
  "title": "semidx",
  "description": "Stop your coding agent from guessing who calls what: local call paths by file and line.",
  "repository": {
    "url": "$repo_url",
    "source": "github"
  },
  "version": "$version",
  "packages": [
    {
      "registryType": "npm",
      "registryBaseUrl": "https://registry.npmjs.org",
      "identifier": "semidx",
      "version": "$version",
      "transport": {
        "type": "stdio"
      },
      "packageArguments": [
        {
          "type": "positional",
          "value": "--root"
        },
        {
          "type": "positional",
          "valueHint": "repository_root",
          "description": "Absolute path of the repository to index",
          "format": "filepath",
          "isRequired": true
        }
      ]
    }
  ]
}
EOF

# --- Build record ----------------------------------------------------------

{
    echo "version: $version"
    echo "commit: $commit"
    echo "target: $target_triple (ReleaseSafe)"
    echo "binary minos: $bin_minos"
    echo "zig: $actual_zig"
    echo "tree-sitter runtime: $ts_version ($ts_prefix_real, minos $ts_minos)"
    for lang in $grammars; do
        upper=$(echo "$lang" | tr '[:lower:]' '[:upper:]')
        echo "tree-sitter-$lang: $(pinned "${upper}_REF")"
    done
    echo "linked libraries: $(tr '\n' ' ' <"$work/dylibs")"
    echo "sha256 bin/semidx-mcp: $binary_sha"
    echo "sha256 $archive: $archive_sha"
    echo "sha256 $npm_tgz: $npm_sha"
} >"$out_dir/BUILD_INFO.txt"

cat "$out_dir/BUILD_INFO.txt"
echo "package-release: wrote $out_dir"
