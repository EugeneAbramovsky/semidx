#!/bin/sh
# Start semidx-mcp for an MCP client.
#
# Usage: scripts/semidx-mcp.sh [--installed | --dev] [semidx-mcp options]
#
# By default (and with --installed, kept for compatibility) it runs the
# released semidx-mcp installed by Homebrew or npm, and fails instead of
# falling back to the source build. With --dev it runs the source build in
# <checkout>/zig-out/bin, only when targeting this semidx repository itself.
# Without --root it indexes SEMIDX_ROOT, or else the Git root of the working
# directory.
set -eu

script_dir=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd -P)
semidx_root=$(CDPATH= cd -- "$script_dir/.." && pwd -P)
source_build="$semidx_root/zig-out/bin/semidx-mcp"

installed=0
dev=0
has_root=0
want_root_value=0
configured_root=""
passthrough=0
for arg in "$@"; do
    shift
    if [ "$want_root_value" -eq 1 ]; then
        configured_root=$arg
        want_root_value=0
        set -- "$@" "$arg"
        continue
    fi
    case "$arg" in
        --installed) installed=1; continue ;;
        --dev) dev=1; continue ;;
        --root) has_root=1; want_root_value=1 ;;
        --root=*) has_root=1; configured_root=${arg#--root=} ;;
        --help|-h|--version) passthrough=1 ;;
    esac
    set -- "$@" "$arg"
done

if [ "$want_root_value" -eq 1 ]; then
    echo "semidx-mcp.sh: --root needs a directory" >&2
    exit 2
fi

if [ "$installed" -eq 1 ] && [ "$dev" -eq 1 ]; then
    echo "semidx-mcp.sh: --installed and --dev cannot be used together" >&2
    exit 2
fi

if [ "$dev" -eq 1 ]; then
    if [ "$has_root" -eq 1 ]; then
        dev_target=$configured_root
    elif [ "${SEMIDX_ROOT:-}" ]; then
        dev_target=$SEMIDX_ROOT
    elif git_root=$(git -C "${PWD:-.}" rev-parse --show-toplevel 2>/dev/null); then
        dev_target=$git_root
    else
        dev_target=${PWD:-.}
    fi
    resolved_target=$(CDPATH= cd -- "$dev_target" 2>/dev/null && pwd -P) || resolved_target=""
    if [ "$resolved_target" != "$semidx_root" ]; then
        echo "semidx-mcp.sh: --dev may only target the semidx checkout ($semidx_root), got $dev_target" >&2
        exit 2
    fi
    binary=$source_build
    if [ ! -x "$binary" ]; then
        echo "semidx-mcp binary not found at $binary" >&2
        echo "Build it first: cd $semidx_root && zig build" >&2
        exit 1
    fi
else
    # An MCP client started from the desktop may not have the Homebrew prefix on
    # PATH, so after PATH look in Homebrew's documented default prefixes:
    # /opt/homebrew (macOS on Apple silicon), /usr/local (macOS on Intel), and
    # /home/linuxbrew/.linuxbrew (Linux). https://docs.brew.sh/Installation
    binary=$(command -v semidx-mcp 2>/dev/null || true)
    if [ -z "$binary" ]; then
        fallback_dirs=${SEMIDX_MCP_FALLBACK_BINDIRS-/opt/homebrew/bin:/usr/local/bin:/home/linuxbrew/.linuxbrew/bin}
        old_ifs=$IFS
        IFS=:
        set -f
        for dir in $fallback_dirs; do
            [ -n "$dir" ] || continue
            candidate="$dir/semidx-mcp"
            if [ -x "$candidate" ]; then
                binary=$candidate
                break
            fi
        done
        set +f
        IFS=$old_ifs
    fi
    if [ -z "$binary" ]; then
        echo "semidx-mcp.sh: found no installed semidx-mcp on PATH or in the Homebrew prefixes" >&2
        echo "Install it: brew install eugeneabramovsky/tap/semidx, or npm install -g semidx" >&2
        exit 1
    fi
    check_path=$binary
    if [ -L "$check_path" ]; then
        link_target=$(readlink "$check_path" 2>/dev/null || true)
        case "$link_target" in
            /*) check_path=$link_target ;;
            ?*) check_path="$(dirname -- "$check_path")/$link_target" ;;
        esac
    fi
    resolved_dir=$(CDPATH= cd -- "$(dirname -- "$check_path")" 2>/dev/null && pwd -P) || resolved_dir=""
    case "$resolved_dir" in
        "$semidx_root"/zig-out|"$semidx_root"/zig-out/*)
            echo "semidx-mcp.sh: resolved to the source build $binary; remove zig-out/bin from PATH or pass --dev inside $semidx_root" >&2
            exit 1
            ;;
    esac
fi

if [ "$passthrough" -eq 1 ] || [ "$has_root" -eq 1 ]; then
    [ "$passthrough" -eq 1 ] || echo "semidx-mcp.sh: running $binary" >&2
    exec "$binary" "$@"
fi

if [ "${SEMIDX_ROOT:-}" ]; then
    root=$SEMIDX_ROOT
elif git_root=$(git -C "${PWD:-.}" rev-parse --show-toplevel 2>/dev/null); then
    root=$git_root
else
    echo "semidx root is not configured and current directory is not inside a Git repository" >&2
    echo "Pass --root /path/to/repository or set SEMIDX_ROOT=/path/to/repository" >&2
    exit 2
fi

echo "semidx-mcp.sh: running $binary" >&2
exec "$binary" --root "$root" "$@"
