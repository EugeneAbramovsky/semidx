#!/usr/bin/env bash
# Prepare a clean Linux machine to build and test semidx.
#
# Usage: scripts/setup-linux-ci.sh <dir> [--zig-only]
#
# Downloads the Zig release named in .zigversion and checks it against the
# digest pinned below, builds the tree-sitter runtime from its pinned commit
# into <dir>/tree-sitter, and runs scripts/setup-tree-sitter-grammars.sh. This
# is the only step of a verification run that uses the network. `--zig-only`
# stops after Zig: the shared core needs no parser input.
#
# Prints the environment the build needs. In GitHub Actions it also writes it to
# GITHUB_ENV and GITHUB_PATH.
#
# Requires curl, git, sha256sum, shuf, tar and xz.
set -euo pipefail

ZIG_ONLY="${2:-}"
if [[ $# -lt 1 || $# -gt 2 || ( -n "$ZIG_ONLY" && "$ZIG_ONLY" != "--zig-only" ) ]]; then
  echo "usage: scripts/setup-linux-ci.sh <dir> [--zig-only]" >&2
  exit 2
fi
for tool in curl git sha256sum shuf tar xz; do
  command -v "$tool" >/dev/null 2>&1 || { echo "error: required tool not found: $tool" >&2; exit 1; }
done

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
mkdir -p "$1"
OUT_DIR="$(cd "$1" && pwd)"
ZIG_VERSION="$(tr -d '[:space:]' < "$ROOT_DIR/.zigversion")"
MACHINE="$(uname -m)"

# Digests from https://ziglang.org/download/index.json. A new Zig version needs
# its own lines here.
case "$ZIG_VERSION/$MACHINE" in
  0.17.1/x86_64) ZIG_SHA256=3581863e3cbcfd0fce0efc682ce7e9e93da96668a977791d356a26d2a7e9b17a ;;
  0.17.1/aarch64) ZIG_SHA256=a1546d5646eb184437918d6635ca6b762a0e889eac09cef720ee7a1ed3fe7795 ;;
  *) echo "error: no pinned digest for Zig $ZIG_VERSION on $MACHINE" >&2; exit 1 ;;
esac

# tree-sitter v0.26.3, the runtime version the macOS release links.
RUNTIME_REPO="https://github.com/tree-sitter/tree-sitter.git"
RUNTIME_REF="cd4b6e2ef996d4baca12caadb78dffc8b55bc869"

ZIG_NAME="zig-$MACHINE-linux-$ZIG_VERSION"
ZIG_ARCHIVE="$OUT_DIR/$ZIG_NAME.tar.xz"

# Automation should download from the community mirrors, not from ziglang.org
# (https://ziglang.org/download/community-mirrors/). The pinned digest decides
# whether a download is accepted, whoever served it.
fetch_zig() {
  local url="$1"
  if ! curl -fsSL --connect-timeout 15 --max-time 180 -o "$ZIG_ARCHIVE" "$url"; then
    echo "warning: could not download $url" >&2
    return 1
  fi
  if ! echo "$ZIG_SHA256  $ZIG_ARCHIVE" | sha256sum -c - >/dev/null; then
    echo "warning: $url does not have the pinned digest" >&2
    return 1
  fi
  echo "zig_source=$url"
}

fetched=no
mirrors="$(curl -fsSL --retry 3 https://ziglang.org/download/community-mirrors.txt | shuf)" ||
  { echo "warning: no mirror list, using ziglang.org" >&2; mirrors=""; }
for mirror in $mirrors; do
  if fetch_zig "$mirror/$ZIG_NAME.tar.xz"; then fetched=yes; break; fi
done
[[ "$fetched" == yes ]] || fetch_zig "https://ziglang.org/download/$ZIG_VERSION/$ZIG_NAME.tar.xz" ||
  { echo "error: could not download Zig $ZIG_VERSION" >&2; exit 1; }
tar -xJf "$ZIG_ARCHIVE" -C "$OUT_DIR"
export PATH="$OUT_DIR/$ZIG_NAME:$PATH"
"$ROOT_DIR/scripts/check-zig-version.sh"
echo "zig=$OUT_DIR/$ZIG_NAME/zig"
if [[ -n "${GITHUB_PATH:-}" ]]; then
  echo "$OUT_DIR/$ZIG_NAME" >> "$GITHUB_PATH"
fi
[[ -z "$ZIG_ONLY" ]] || exit 0

git init -q "$OUT_DIR/tree-sitter-source"
for attempt in 1 2 3; do
  if git -C "$OUT_DIR/tree-sitter-source" fetch -q --depth 1 "$RUNTIME_REPO" "$RUNTIME_REF"; then break; fi
  echo "warning: download attempt $attempt of 3 failed: $RUNTIME_REPO" >&2
  [[ "$attempt" -lt 3 ]] || exit 1
  sleep $((attempt * 5))
done
git -C "$OUT_DIR/tree-sitter-source" checkout -q --detach FETCH_HEAD
PREFIX="$OUT_DIR/tree-sitter"
mkdir -p "$PREFIX/include" "$PREFIX/lib"
cp -R "$OUT_DIR/tree-sitter-source/lib/include/tree_sitter" "$PREFIX/include/"
zig cc -O2 -std=c11 -D_POSIX_C_SOURCE=200112L -D_DEFAULT_SOURCE \
  -I "$OUT_DIR/tree-sitter-source/lib/include" -I "$OUT_DIR/tree-sitter-source/lib/src" \
  -c "$OUT_DIR/tree-sitter-source/lib/src/lib.c" -o "$OUT_DIR/tree-sitter-runtime.o"
zig ar rcs "$PREFIX/lib/libtree-sitter.a" "$OUT_DIR/tree-sitter-runtime.o"

"$ROOT_DIR/scripts/setup-tree-sitter-grammars.sh"

echo "export SEMIDX_TREE_SITTER_PREFIX=$PREFIX"
if [[ -n "${GITHUB_ENV:-}" ]]; then
  echo "SEMIDX_TREE_SITTER_PREFIX=$PREFIX" >> "$GITHUB_ENV"
fi
