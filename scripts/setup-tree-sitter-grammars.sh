#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
GRAMMARS_DIR="${SEMIDX_TREE_SITTER_GRAMMARS_DIR:-$ROOT_DIR/.tree-sitter-grammars}"
MANAGED_BIN_DIR="${SEMIDX_TREE_SITTER_MANAGED_BIN_DIR:-$GRAMMARS_DIR/bin}"
MANAGED_TREE_SITTER_CLI="$MANAGED_BIN_DIR/tree-sitter"
TREE_SITTER_CLI_SOURCE="${SEMIDX_TREE_SITTER_CLI_PATH:-}"
RUNTIME_REPO="${SEMIDX_TREE_SITTER_RUNTIME_REPO:-https://github.com/tree-sitter/tree-sitter.git}"
# v0.26.3
RUNTIME_REF="${SEMIDX_TREE_SITTER_RUNTIME_REF:-cd4b6e2ef996d4baca12caadb78dffc8b55bc869}"
# The sources of translate-c at this commit with its one dependency, arocc, in a
# release of this repository: their own host has been down when a build needed
# them (ADR 039). The digest decides whether the archive is accepted. A new
# revision needs its own archive and digest.
TRANSLATE_C_REF="$(cat "$ROOT_DIR/scripts/tree-sitter-translate-c.rev")"
TRANSLATE_C_URL="https://github.com/EugeneAbramovsky/semidx/releases/download/build-inputs-translate-c/translate-c-$TRANSLATE_C_REF.tar.gz"
TRANSLATE_C_SHA256="53f2f17fbbbc0e9cae2e824b5a6cdb99ca801a54c05490ae316f0c3d5b4ceddc"
ZIG_VERSION="$(cat "$ROOT_DIR/.zigversion")"
CLOJURE_REPO="${SEMIDX_TREE_SITTER_CLOJURE_GRAMMAR_REPO:-https://github.com/sogaiu/tree-sitter-clojure.git}"
JAVA_REPO="${SEMIDX_TREE_SITTER_JAVA_GRAMMAR_REPO:-https://github.com/tree-sitter/tree-sitter-java.git}"
ZIG_REPO="${SEMIDX_TREE_SITTER_ZIG_GRAMMAR_REPO:-https://github.com/tree-sitter-grammars/tree-sitter-zig.git}"
PYTHON_REPO="${SEMIDX_TREE_SITTER_PYTHON_GRAMMAR_REPO:-https://github.com/tree-sitter/tree-sitter-python.git}"
ELIXIR_REPO="${SEMIDX_TREE_SITTER_ELIXIR_GRAMMAR_REPO:-https://github.com/elixir-lang/tree-sitter-elixir.git}"
KOTLIN_REPO="${SEMIDX_TREE_SITTER_KOTLIN_GRAMMAR_REPO:-https://github.com/tree-sitter-grammars/tree-sitter-kotlin.git}"
SWIFT_REPO="${SEMIDX_TREE_SITTER_SWIFT_GRAMMAR_REPO:-https://github.com/alex-pinkus/tree-sitter-swift.git}"
TYPESCRIPT_REPO="${SEMIDX_TREE_SITTER_TYPESCRIPT_GRAMMAR_REPO:-https://github.com/tree-sitter/tree-sitter-typescript.git}"
CLOJURE_REF="${SEMIDX_TREE_SITTER_CLOJURE_GRAMMAR_REF:-e43eff80d17cf34852dcd92ca5e6986d23a7040f}"
JAVA_REF="${SEMIDX_TREE_SITTER_JAVA_GRAMMAR_REF:-e10607b45ff745f5f876bfa3e94fbcc6b44bdc11}"
ZIG_REF="${SEMIDX_TREE_SITTER_ZIG_GRAMMAR_REF:-6479aa13f32f701c383083d8b28360ebd682fb7d}"
# v0.25.0
PYTHON_REF="${SEMIDX_TREE_SITTER_PYTHON_GRAMMAR_REF:-293fdc02038ee2bf0e2e206711b69c90ac0d413f}"
# v0.3.5
ELIXIR_REF="${SEMIDX_TREE_SITTER_ELIXIR_GRAMMAR_REF:-e2d9e6e0e76b0c436fa48a0b8c32a031d0cbdf49}"
# v1.1.0
KOTLIN_REF="${SEMIDX_TREE_SITTER_KOTLIN_GRAMMAR_REF:-77dd60ea0a9003ce062c9728a513ffe1aaff8c82}"
# 0.7.4-with-generated-files
SWIFT_REF="${SEMIDX_TREE_SITTER_SWIFT_GRAMMAR_REF:-82bb3a533e0801fd2bbaa11dc49676e10bf41948}"
# v0.23.2
TYPESCRIPT_REF="${SEMIDX_TREE_SITTER_TYPESCRIPT_GRAMMAR_REF:-f975a621f4e7f532fe322e13c4f79495e0a7b2e7}"
ENV_FILE=""

while [[ $# -gt 0 ]]; do
  case "$1" in
    --write-env-file)
      ENV_FILE="${2:-}"
      shift 2
      ;;
    *)
      echo "unknown argument: $1" >&2
      exit 1
      ;;
  esac
done

# Product grammars: exactly the checkouts `build.zig` compiles, in the order of
# its `grammar_checkouts` list. This script fetches nothing the build does not
# compile; analysis tooling that needs other grammars owns its own setup.
PRODUCT_GRAMMARS=("tree-sitter-java" "tree-sitter-clojure" "tree-sitter-zig" "tree-sitter-python" "tree-sitter-elixir" "tree-sitter-kotlin" "tree-sitter-swift" "tree-sitter-typescript/typescript" "tree-sitter-typescript/tsx")

# Fail before any network access when this list and `build.zig` disagree.
check_grammars_match_build() {
  local build_file="$ROOT_DIR/build.zig"
  local declared
  declared="$(sed -n 's/^const grammar_checkouts = \[_\]\[\]const u8{ \(.*\) };$/\1/p' "$build_file" | tr -d '",')"
  if [[ -z "$declared" ]]; then
    echo "error: could not read grammar_checkouts from $build_file" >&2
    exit 1
  fi
  if [[ "$(echo $declared)" != "${PRODUCT_GRAMMARS[*]}" ]]; then
    echo "error: PRODUCT_GRAMMARS disagrees with grammar_checkouts in $build_file" >&2
    echo "  build.zig: $(echo $declared)" >&2
    echo "  script:    ${PRODUCT_GRAMMARS[*]}" >&2
    exit 1
  fi
}

check_grammars_match_build
"$ROOT_DIR/scripts/check-zig-version.sh"

mkdir -p "$GRAMMARS_DIR" "$MANAGED_BIN_DIR"

# A download can break halfway. Try it three times and say so; everything that is
# not a download runs once.
retry_download() {
  local attempt
  for attempt in 1 2 3; do
    if "$@"; then return 0; fi
    echo "warning: download attempt $attempt of 3 failed: $*" >&2
    sleep $((attempt * 5))
  done
  echo "error: could not complete the download: $*" >&2
  return 1
}

sync_checkout() {
  local name="$1"
  local repo="$2"
  local ref="$3"
  local dir="$GRAMMARS_DIR/$name"

  if [[ -d "$dir/.git" ]]; then
    # A full commit id that is already present cannot move, so a rerun needs no
    # network access. Any other ref is fetched so it resolves against origin.
    if [[ "$ref" =~ ^[0-9a-f]{40}$ ]] && git -C "$dir" cat-file -e "$ref^{commit}" 2>/dev/null; then
      :
    else
      retry_download git -C "$dir" fetch --tags --force --prune origin >/dev/null
    fi
  else
    retry_download git clone --no-checkout --filter=blob:none "$repo" "$dir" >/dev/null
  fi

  # A partial clone downloads the files of the commit here.
  retry_download git -C "$dir" checkout --detach "$ref" >/dev/null
}

# The runtime that `build.zig` compiles beside the grammars.
sync_checkout "tree-sitter-runtime" "$RUNTIME_REPO" "$RUNTIME_REF"

for grammar in "${PRODUCT_GRAMMARS[@]}"; do
  case "$grammar" in
    tree-sitter-clojure) sync_checkout "$grammar" "$CLOJURE_REPO" "$CLOJURE_REF" ;;
    tree-sitter-java) sync_checkout "$grammar" "$JAVA_REPO" "$JAVA_REF" ;;
    tree-sitter-zig) sync_checkout "$grammar" "$ZIG_REPO" "$ZIG_REF" ;;
    tree-sitter-python) sync_checkout "$grammar" "$PYTHON_REPO" "$PYTHON_REF" ;;
    tree-sitter-elixir) sync_checkout "$grammar" "$ELIXIR_REPO" "$ELIXIR_REF" ;;
    tree-sitter-kotlin) sync_checkout "$grammar" "$KOTLIN_REPO" "$KOTLIN_REF" ;;
    tree-sitter-swift) sync_checkout "$grammar" "$SWIFT_REPO" "$SWIFT_REF" ;;
    tree-sitter-typescript/typescript) sync_checkout "tree-sitter-typescript" "$TYPESCRIPT_REPO" "$TYPESCRIPT_REF" ;;
    tree-sitter-typescript/tsx) ;;
    *)
      echo "error: no repository and ref configured for $grammar" >&2
      exit 1
      ;;
  esac
done

TRANSLATE_C_PREFIX="$GRAMMARS_DIR/.translate-c/$ZIG_VERSION/$TRANSLATE_C_REF"
if [[ ! -x "$TRANSLATE_C_PREFIX/bin/translate-c" ||
      ! -f "$TRANSLATE_C_PREFIX/lib/c_builtins.zig" ||
      ! -f "$TRANSLATE_C_PREFIX/lib/helpers.zig" ||
      ! -f "$TRANSLATE_C_PREFIX/include/stdint.h" ]]; then
  TRANSLATE_C_WORK="$(mktemp -d "$GRAMMARS_DIR/.translate-c-build.XXXXXX")"
  trap 'rm -rf "$TRANSLATE_C_WORK"' EXIT
  retry_download curl -fsSL --connect-timeout 15 --max-time 180 \
    -o "$TRANSLATE_C_WORK/source.tar.gz" "$TRANSLATE_C_URL"
  # Linux has sha256sum, macOS has shasum.
  SHA256_TOOL=(shasum -a 256)
  if command -v sha256sum >/dev/null 2>&1; then SHA256_TOOL=(sha256sum); fi
  TRANSLATE_C_ACTUAL="$("${SHA256_TOOL[@]}" "$TRANSLATE_C_WORK/source.tar.gz" | cut -d' ' -f1)"
  if [[ "$TRANSLATE_C_ACTUAL" != "$TRANSLATE_C_SHA256" ]]; then
    echo "error: $TRANSLATE_C_URL has the digest $TRANSLATE_C_ACTUAL, not the pinned $TRANSLATE_C_SHA256" >&2
    exit 1
  fi
  tar -xzf "$TRANSLATE_C_WORK/source.tar.gz" -C "$TRANSLATE_C_WORK"
  # `--system` takes arocc from the archive and turns fetching off.
  (cd "$TRANSLATE_C_WORK/translate-c" &&
    zig build --system "$PWD/zig-pkg" --prefix "$TRANSLATE_C_PREFIX" -Doptimize=fast)
fi
echo "translate_c=$TRANSLATE_C_PREFIX/bin/translate-c"

if [[ -z "$TREE_SITTER_CLI_SOURCE" ]]; then
  TREE_SITTER_CLI_SOURCE="$(command -v tree-sitter || true)"
fi

if [[ -n "$TREE_SITTER_CLI_SOURCE" && -x "$TREE_SITTER_CLI_SOURCE" ]]; then
  if [[ "$TREE_SITTER_CLI_SOURCE" != "$MANAGED_TREE_SITTER_CLI" ]]; then
    ln -sf "$TREE_SITTER_CLI_SOURCE" "$MANAGED_TREE_SITTER_CLI"
  fi
  TREE_SITTER_CLI_PATH="$MANAGED_TREE_SITTER_CLI"
  TREE_SITTER_CLI_STATUS="managed"
else
  TREE_SITTER_CLI_PATH=""
  TREE_SITTER_CLI_STATUS="unavailable"
fi

CLOJURE_PATH="$GRAMMARS_DIR/tree-sitter-clojure"
JAVA_PATH="$GRAMMARS_DIR/tree-sitter-java"
ZIG_PATH="$GRAMMARS_DIR/tree-sitter-zig"
PYTHON_PATH="$GRAMMARS_DIR/tree-sitter-python"
ELIXIR_PATH="$GRAMMARS_DIR/tree-sitter-elixir"
KOTLIN_PATH="$GRAMMARS_DIR/tree-sitter-kotlin"
SWIFT_PATH="$GRAMMARS_DIR/tree-sitter-swift"
TYPESCRIPT_PATH="$GRAMMARS_DIR/tree-sitter-typescript"

if [[ -n "$ENV_FILE" ]]; then
  {
    if [[ -n "$TREE_SITTER_CLI_PATH" ]]; then
      echo "SEMIDX_TREE_SITTER_CLI_PATH=$TREE_SITTER_CLI_PATH"
    fi
    echo "SEMIDX_TREE_SITTER_CLOJURE_GRAMMAR_PATH=$CLOJURE_PATH"
    echo "SEMIDX_TREE_SITTER_JAVA_GRAMMAR_PATH=$JAVA_PATH"
    echo "SEMIDX_TREE_SITTER_ZIG_GRAMMAR_PATH=$ZIG_PATH"
    echo "SEMIDX_TREE_SITTER_PYTHON_GRAMMAR_PATH=$PYTHON_PATH"
    echo "SEMIDX_TREE_SITTER_ELIXIR_GRAMMAR_PATH=$ELIXIR_PATH"
    echo "SEMIDX_TREE_SITTER_KOTLIN_GRAMMAR_PATH=$KOTLIN_PATH"
    echo "SEMIDX_TREE_SITTER_SWIFT_GRAMMAR_PATH=$SWIFT_PATH"
    echo "SEMIDX_TREE_SITTER_TYPESCRIPT_GRAMMAR_PATH=$TYPESCRIPT_PATH"
  } > "$ENV_FILE"
  echo "wrote_env_file=$ENV_FILE"
fi

echo "tree_sitter_cli_status=$TREE_SITTER_CLI_STATUS"
if [[ -n "$TREE_SITTER_CLI_PATH" ]]; then
  echo "tree_sitter_cli=$TREE_SITTER_CLI_PATH"
fi
echo "tree_sitter_clojure_grammar=$CLOJURE_PATH"
echo "tree_sitter_java_grammar=$JAVA_PATH"
echo "tree_sitter_zig_grammar=$ZIG_PATH"
echo "tree_sitter_python_grammar=$PYTHON_PATH"
echo "tree_sitter_elixir_grammar=$ELIXIR_PATH"
echo "tree_sitter_kotlin_grammar=$KOTLIN_PATH"
echo "tree_sitter_swift_grammar=$SWIFT_PATH"
echo "tree_sitter_typescript_grammar=$TYPESCRIPT_PATH"
echo "tree_sitter_runtime=$GRAMMARS_DIR/tree-sitter-runtime"
echo "tree_sitter_runtime_ref=$RUNTIME_REF"
echo "tree_sitter_clojure_ref=$CLOJURE_REF"
echo "tree_sitter_java_ref=$JAVA_REF"
echo "tree_sitter_zig_ref=$ZIG_REF"
echo "tree_sitter_python_ref=$PYTHON_REF"
echo "tree_sitter_elixir_ref=$ELIXIR_REF"
echo "tree_sitter_kotlin_ref=$KOTLIN_REF"
echo "tree_sitter_swift_ref=$SWIFT_REF"
echo "tree_sitter_typescript_ref=$TYPESCRIPT_REF"

if [[ -n "$TREE_SITTER_CLI_PATH" ]]; then
  echo "export SEMIDX_TREE_SITTER_CLI_PATH=$TREE_SITTER_CLI_PATH"
fi
echo "export SEMIDX_TREE_SITTER_CLOJURE_GRAMMAR_PATH=$CLOJURE_PATH"
echo "export SEMIDX_TREE_SITTER_JAVA_GRAMMAR_PATH=$JAVA_PATH"
echo "export SEMIDX_TREE_SITTER_ZIG_GRAMMAR_PATH=$ZIG_PATH"
echo "export SEMIDX_TREE_SITTER_PYTHON_GRAMMAR_PATH=$PYTHON_PATH"
echo "export SEMIDX_TREE_SITTER_ELIXIR_GRAMMAR_PATH=$ELIXIR_PATH"
echo "export SEMIDX_TREE_SITTER_KOTLIN_GRAMMAR_PATH=$KOTLIN_PATH"
echo "export SEMIDX_TREE_SITTER_SWIFT_GRAMMAR_PATH=$SWIFT_PATH"
echo "export SEMIDX_TREE_SITTER_TYPESCRIPT_GRAMMAR_PATH=$TYPESCRIPT_PATH"
