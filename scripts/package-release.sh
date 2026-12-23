#!/bin/sh
# Build and package one release of semidx-mcp for every supported platform.
#
# Usage: scripts/package-release.sh [--commit <rev>] [--out <dir>]
#
# The build reads only the committed tree of <rev> (default HEAD), exported
# with `git archive`, so uncommitted files cannot reach the artifact. Parser
# inputs are the local pinned grammar and tree-sitter runtime checkouts, as for
# any build (ADR 002, ADR 033); nothing is fetched.
#
# Environment:
#   SEMIDX_TREE_SITTER_GRAMMARS_DIR  grammar checkouts (default: <repo>/.tree-sitter-grammars)
#
# Output, under <dir> (default: <repo>/dist/<version>), for each <platform> of
# macos-arm64, linux-x64 and linux-arm64:
#   semidx-<version>-<platform>.tar.gz          the release archive
#   semidx-<version>-<platform>.tar.gz.sha256   its SHA-256, in `shasum` format
#   semidx-<os>-<cpu>-<version>.tgz             the npm package holding its binary
# and once:
#   semidx-<version>.tgz                        the npm package with the launcher
#   semidx.rb                                   the Homebrew formula for the release URLs
#   semidx.local.rb                             the same formula reading the local archives
#   server.json                                 the MCP Registry manifest
#   BUILD_INFO.txt                              inputs and digests of this build
#
# A Linux binary cannot run on the build host, so it is checked statically here;
# running it belongs to the release qualification.
#
# Requires git, zig (the exact `.zigversion`), shasum, bsdtar, gzip, file,
# otool, vtool, lipo, codesign and npm. A missing tool or a mismatched input
# fails the run.

set -eu

repo_url="https://github.com/EugeneAbramovsky/semidx"
registry_name="io.github.EugeneAbramovsky/semidx"
min_macos="15.0"
homebrew_macos="sequoia"
# <platform>:<zig target>:<npm os>:<npm cpu>. The Linux binaries are static and
# carry no debug information (ADR 033).
platforms="macos-arm64:aarch64-macos.15.0:darwin:arm64 linux-x64:x86_64-linux-musl:linux:x64 linux-arm64:aarch64-linux-musl:linux:arm64"
# Every target is built for its architecture's baseline CPU, so that a binary
# uses no instruction an older processor of that architecture lacks. Zig already
# defaults to it for a named target; passing it keeps the release independent of
# that default, and BUILD_INFO.txt records it.
cpu="baseline"

fail() {
    echo "package-release: $*" >&2
    exit 1
}

need() {
    command -v "$1" >/dev/null 2>&1 || fail "required tool not found: $1"
}

for tool in git zig shasum bsdtar gzip file otool vtool lipo codesign npm; do need "$tool"; done

script_dir=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd -P)
repo_root=$(CDPATH= cd -- "$script_dir/.." && pwd -P)

rev="HEAD"
out_dir=""
while [ $# -gt 0 ]; do
    case "$1" in
        --commit) [ $# -ge 2 ] || fail "--commit needs a revision"; rev=$2; shift 2 ;;
        --out) [ $# -ge 2 ] || fail "--out needs a directory"; out_dir=$2; shift 2 ;;
        -h|--help) sed -n '2,31p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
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
ts_source="$grammars_dir/tree-sitter-runtime"
[ -d "$grammars_dir" ] || fail "grammar directory not found: $grammars_dir (run scripts/setup-tree-sitter-grammars.sh)"
[ -f "$ts_source/LICENSE" ] || fail "no tree-sitter runtime checkout: $ts_source (run scripts/setup-tree-sitter-grammars.sh)"
[ -f "$ts_source/lib/src/unicode/LICENSE" ] || fail "no Unicode license in $ts_source"
ts_version=$(sed -n 's/^VERSION := //p' "$ts_source/Makefile")
[ -n "$ts_version" ] || fail "no VERSION in $ts_source/Makefile"
# A prefix from the environment would replace the pinned runtime in the build.
unset SEMIDX_TREE_SITTER_PREFIX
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

# The fields of one entry of $platforms.
split_platform() {
    platform=${1%%:*}
    rest=${1#*:}
    target=${rest%%:*}
    rest=${rest#*:}
    npm_os=${rest%%:*}
    npm_cpu=${rest#*:}
}

# --- Parser inputs ---------------------------------------------------------

setup_script="$work/setup-tree-sitter-grammars.sh"
git -C "$repo_root" show "$commit:scripts/setup-tree-sitter-grammars.sh" >"$setup_script"

# The pinned default of one variable in the setup script, such as JAVA_REF.
pinned() {
    sed -n "s/^$1=\"\${[A-Z_]*:-\([^}]*\)}\"\$/\1/p" "$setup_script"
}

ts_ref=$(pinned RUNTIME_REF)
[ -n "$ts_ref" ] || fail "no pinned RUNTIME_REF in the setup script at $commit"
[ "$(git -C "$ts_source" rev-parse HEAD)" = "$ts_ref" ] || fail "the tree-sitter runtime is not at the pinned $ts_ref"
[ -z "$(git -C "$ts_source" status --porcelain)" ] || fail "the tree-sitter runtime has local changes"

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

# --- Build -----------------------------------------------------------------

mkdir "$work/src"
git -C "$repo_root" archive --format=tar "$commit" | (cd "$work/src" && bsdtar -xf -)
launcher="$work/src/packaging/npm/semidx-mcp.js"
[ -f "$launcher" ] || fail "no npm launcher at packaging/npm/semidx-mcp.js in $commit"

for entry in $platforms; do
    split_platform "$entry"
    strip=false
    [ "$npm_os" = "linux" ] && strip=true
    (
        cd "$work/src"
        zig build install \
            -Doptimize=ReleaseSafe \
            -Dtarget="$target" \
            -Dcpu="$cpu" \
            -Dstrip="$strip" \
            -Drelease-time="$commit_time" \
            -Dgrammars-dir="$grammars_dir" \
            --prefix "$work/out-$platform" \
            --cache-dir "$work/cache"
    ) || fail "the build for $target failed"
    [ -x "$work/out-$platform/bin/semidx-mcp" ] || fail "the build for $target produced no semidx-mcp"
done

# --- Check the binaries ----------------------------------------------------

check_macos() {
    [ "$(lipo -archs "$1")" = "arm64" ] || fail "semidx-mcp is not arm64-only: $(lipo -archs "$1")"
    bin_minos=$(vtool -show-build "$1" | sed -n 's/^ *minos //p')
    [ "$bin_minos" = "$min_macos" ] || fail "semidx-mcp minos is $bin_minos, expected $min_macos"
    otool -L "$1" | tail -n +2 | awk '{ print $1 }' >"$work/dylibs"
    if grep -v '^/usr/lib/' "$work/dylibs" >/dev/null; then
        fail "semidx-mcp links a library outside /usr/lib: $(grep -v '^/usr/lib/' "$work/dylibs" | tr '\n' ' ')"
    fi
    codesign --verify "$1" || fail "semidx-mcp has no valid code signature"
    reported=$("$1" --version)
    [ "$reported" = "semidx-mcp $version" ] || fail "semidx-mcp --version reports '$reported', expected 'semidx-mcp $version'"
}

check_linux() {
    described=$(file -b "$1")
    case "$described" in
        "ELF 64-bit LSB executable, $2,"*"statically linked"*stripped*) ;;
        *) fail "$1 is not a static, stripped $2 executable: $described" ;;
    esac
}

for entry in $platforms; do
    split_platform "$entry"
    case "$platform" in
        macos-arm64) check_macos "$work/out-$platform/bin/semidx-mcp" ;;
        linux-x64) check_linux "$work/out-$platform/bin/semidx-mcp" "x86-64" ;;
        linux-arm64) check_linux "$work/out-$platform/bin/semidx-mcp" "ARM aarch64" ;;
        *) fail "no binary check for $platform" ;;
    esac
done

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
    cat "$ts_source/LICENSE"
    echo '```'
    echo
    echo "### Unicode data files in the runtime"
    echo
    echo '```text'
    cat "$ts_source/lib/src/unicode/LICENSE"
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

# --- Release archives and platform packages --------------------------------

# Every archive entry carries the commit time, a fixed owner and a fixed order.
stamp=$(date -r "$commit_time" +%Y%m%d%H%M.%S)

pack() {
    npm pack "$1" --ignore-scripts --pack-destination "$out_dir" >"$work/npm-pack.log" 2>&1 ||
        { cat "$work/npm-pack.log" >&2; fail "npm pack of $1 failed"; }
}

: >"$work/digests"
for entry in $platforms; do
    split_platform "$entry"
    name="semidx-$version-$platform"
    archive="$name.tar.gz"
    stage="$work/stage-$platform/$name"
    mkdir -p "$stage/bin"
    cp "$work/out-$platform/bin/semidx-mcp" "$stage/bin/semidx-mcp"
    chmod 0755 "$stage/bin/semidx-mcp"
    cp "$work/src/LICENSE" "$stage/LICENSE"
    cp "$notices" "$stage/THIRD_PARTY_NOTICES.md"
    chmod 0644 "$stage/LICENSE" "$stage/THIRD_PARTY_NOTICES.md"
    find "$work/stage-$platform" -exec touch -h -t "$stamp" {} +
    (
        cd "$work/stage-$platform"
        COPYFILE_DISABLE=1 bsdtar --format=ustar --uid 0 --gid 0 --uname "" --gname "" \
            --no-xattrs --no-mac-metadata --no-recursion -cf - \
            "$name" "$name/bin" "$name/bin/semidx-mcp" "$name/LICENSE" "$name/THIRD_PARTY_NOTICES.md"
    ) | gzip -9n >"$out_dir/$archive"
    (cd "$out_dir" && shasum -a 256 "$archive" >"$archive.sha256")
    archive_sha=$(cut -d' ' -f1 "$out_dir/$archive.sha256")
    binary_sha=$(shasum -a 256 "$stage/bin/semidx-mcp" | cut -d' ' -f1)

    package="semidx-$npm_os-$npm_cpu"
    package_dir="$work/npm-$platform"
    mkdir -p "$package_dir/bin"
    cp "$stage/bin/semidx-mcp" "$package_dir/bin/semidx-mcp"
    cp "$stage/LICENSE" "$stage/THIRD_PARTY_NOTICES.md" "$package_dir/"
    cat >"$package_dir/package.json" <<EOF
{
  "name": "$package",
  "version": "$version",
  "description": "The semidx-mcp binary for $platform. Install the package semidx, which uses it.",
  "license": "Apache-2.0",
  "homepage": "$repo_url#readme",
  "repository": {
    "type": "git",
    "url": "git+$repo_url.git"
  },
  "files": ["bin/semidx-mcp", "LICENSE", "THIRD_PARTY_NOTICES.md", "README.md"],
  "os": ["$npm_os"],
  "cpu": ["$npm_cpu"],
  "preferUnplugged": true,
  "publishConfig": {
    "access": "public",
    "tag": "latest"
  }
}
EOF
    cat >"$package_dir/README.md" <<EOF
# $package

The native \`semidx-mcp\` $version binary for $platform. Install
[\`semidx\`](https://www.npmjs.com/package/semidx) instead: it installs this
package on $platform and starts the binary.
EOF
    pack "$package_dir"
    package_tgz="$package-$version.tgz"
    [ -f "$out_dir/$package_tgz" ] || fail "npm pack did not produce $package_tgz"
    mkdir "$work/check-$platform"
    bsdtar -xzf "$out_dir/$package_tgz" -C "$work/check-$platform"
    packed_sha=$(shasum -a 256 "$work/check-$platform/package/bin/semidx-mcp" | cut -d' ' -f1)
    [ "$packed_sha" = "$binary_sha" ] || fail "$package_tgz holds another binary than $archive"
    package_sha=$(shasum -a 256 "$out_dir/$package_tgz" | cut -d' ' -f1)
    echo "$platform $binary_sha $archive $archive_sha $package_tgz $package_sha" >>"$work/digests"
done

# The digest of one platform's archive, for the formula.
archive_sha_of() {
    awk -v p="$1" '$1 == p { print $4 }' "$work/digests"
}

# --- npm package -----------------------------------------------------------

npm_dir="$work/npm"
mkdir -p "$npm_dir/bin"
cp "$launcher" "$npm_dir/bin/semidx-mcp.js"
chmod 0755 "$npm_dir/bin/semidx-mcp.js"
cp "$work/src/LICENSE" "$notices" "$npm_dir/"
optional=""
for entry in $platforms; do
    split_platform "$entry"
    optional="$optional${optional:+,}
    \"semidx-$npm_os-$npm_cpu\": \"$version\""
done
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
  "keywords": ["mcp", "mcp-server", "model-context-protocol", "claude-code", "codex", "antigravity", "ai-agents", "coding-agents", "ai-coding", "code-graph", "call-graph", "code-intelligence", "code-navigation", "code-analysis", "static-analysis", "typescript", "java", "kotlin", "python", "swift", "zig", "elixir", "clojure", "tree-sitter", "local-first", "developer-tools"],
  "mcpName": "$registry_name",
  "bin": {
    "semidx-mcp": "bin/semidx-mcp.js"
  },
  "files": ["bin/semidx-mcp.js", "LICENSE", "THIRD_PARTY_NOTICES.md", "README.md"],
  "engines": {
    "node": ">=18"
  },
  "optionalDependencies": {$optional
  },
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

You need macOS 15 or later on Apple silicon, or Linux on x86-64 or arm64. On
other platforms the command says so and points to building from source.

\`\`\`sh
npm install -g semidx
\`\`\`

Connect your agent.

Antigravity (applies to every workspace you open):

\`\`\`sh
agy mcp add semidx "\$(command -v semidx-mcp)"
\`\`\`

Claude Code (run from the root of the repository to index):

\`\`\`sh
claude mcp add semidx -- "\$(command -v semidx-mcp)" --root "\$PWD"
\`\`\`

Codex (run from the root of the repository to index):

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

This package installs the native \`semidx-mcp\` $version binary for your platform
and a small Node launcher that starts it. The server needs no account or API
key, and by default makes no network connections and returns no source text.
Read more in the [project README]($repo_url#readme) and the
[release notes]($repo_url/releases/tag/v$version).
EOF
pack "$npm_dir"
npm_tgz="semidx-$version.tgz"
[ -f "$out_dir/$npm_tgz" ] || fail "npm pack did not produce $npm_tgz"
mkdir "$work/npm-check"
bsdtar -xzf "$out_dir/$npm_tgz" -C "$work/npm-check"
[ -z "$(find "$work/npm-check/package" -name semidx-mcp -type f)" ] || fail "$npm_tgz holds a native binary"
cmp -s "$work/npm-check/package/bin/semidx-mcp.js" "$launcher" || fail "$npm_tgz holds another launcher"
npm_sha=$(shasum -a 256 "$out_dir/$npm_tgz" | cut -d' ' -f1)

# --- Homebrew formula ------------------------------------------------------

# $1 is the base address of the archives, without a trailing slash.
write_formula() {
    cat <<EOF
class Semidx < Formula
  desc "Local MCP server that traces call paths by file and line for coding agents"
  homepage "$repo_url"
  version "$version"
  license "Apache-2.0"

  on_macos do
    depends_on arch: :arm64
    depends_on macos: :$homebrew_macos
    url "$1/semidx-$version-macos-arm64.tar.gz"
    sha256 "$(archive_sha_of macos-arm64)"
  end

  on_linux do
    on_intel do
      url "$1/semidx-$version-linux-x64.tar.gz"
      sha256 "$(archive_sha_of linux-x64)"
    end
    on_arm do
      url "$1/semidx-$version-linux-arm64.tar.gz"
      sha256 "$(archive_sha_of linux-arm64)"
    end
  end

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
write_formula "$repo_url/releases/download/v$version" >"$out_dir/semidx.rb"
write_formula "file://$out_dir" >"$out_dir/semidx.local.rb"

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
    echo "release time: $commit_time ($(date -u -r "$commit_time" +%Y-%m-%dT%H:%M:%SZ))"
    echo "zig: $actual_zig"
    echo "tree-sitter runtime: $ts_version ($ts_ref)"
    for lang in $grammars; do
        upper=$(echo "$lang" | tr '[:lower:]' '[:upper:]')
        echo "tree-sitter-$lang: $(pinned "${upper}_REF")"
    done
    for entry in $platforms; do
        split_platform "$entry"
        echo "$platform: $target, CPU $cpu, ReleaseSafe; $(file -b "$work/out-$platform/bin/semidx-mcp" | cut -d, -f1-2)"
    done
    echo "macos-arm64 minos: $bin_minos; linked libraries: $(tr '\n' ' ' <"$work/dylibs")"
    while read -r platform binary_sha archive archive_sha package_tgz package_sha; do
        echo "sha256 $platform bin/semidx-mcp: $binary_sha"
        echo "sha256 $archive: $archive_sha"
        echo "sha256 $package_tgz: $package_sha"
    done <"$work/digests"
    echo "sha256 $npm_tgz: $npm_sha"
} >"$out_dir/BUILD_INFO.txt"

cat "$out_dir/BUILD_INFO.txt"
echo "package-release: wrote $out_dir"
