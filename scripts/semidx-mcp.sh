#!/bin/sh
# Start semidx-mcp for an MCP client.
#
# Usage: scripts/semidx-mcp.sh [--installed] [semidx-mcp options]
#
# Without --installed it runs the source build in <checkout>/zig-out/bin.
# With --installed it runs the released semidx-mcp installed by Homebrew or npm,
# and fails instead of falling back to the source build. Without --root it
# indexes SEMIDX_ROOT, or else the Git root of the working directory.
set -eu

script_dir=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd -P)
semidx_root=$(CDPATH= cd -- "$script_dir/.." && pwd -P)
source_build="$semidx_root/zig-out/bin/semidx-mcp"

installed=0
has_root=0
passthrough=0
for arg in "$@"; do
    shift
    case "$arg" in
        --installed) installed=1; continue ;;
        --root|--root=*) has_root=1 ;;
        --help|-h|--version) passthrough=1 ;;
    esac
    set -- "$@" "$arg"
done

if [ "$installed" -eq 1 ]; then
    # An MCP client started from the desktop may not have the Homebrew prefix on
    # PATH, so after PATH look in Homebrew's documented default prefixes:
    # /opt/homebrew (macOS on Apple silicon), /usr/local (macOS on Intel), and
    # /home/linuxbrew/.linuxbrew (Linux). https://docs.brew.sh/Installation
    binary=$(command -v semidx-mcp 2>/dev/null || true)
    if [ -z "$binary" ]; then
        for candidate in /opt/homebrew/bin/semidx-mcp /usr/local/bin/semidx-mcp /home/linuxbrew/.linuxbrew/bin/semidx-mcp; do
            if [ -x "$candidate" ]; then
                binary=$candidate
                break
            fi
        done
    fi
    if [ -z "$binary" ]; then
        echo "semidx-mcp.sh: --installed found no installed semidx-mcp on PATH or in the Homebrew prefixes" >&2
        echo "Install it: brew install eugeneabramovsky/tap/semidx, or npm install -g semidx" >&2
        exit 1
    fi
    case "$(CDPATH= cd -- "$(dirname -- "$binary")" && pwd -P)" in
        "$semidx_root"/zig-out/*)
            echo "semidx-mcp.sh: --installed resolved to the source build $binary; remove zig-out/bin from PATH" >&2
            exit 1
            ;;
    esac
else
    binary=$source_build
    if [ ! -x "$binary" ]; then
        echo "semidx-mcp binary not found at $binary" >&2
        echo "Build it first: cd $semidx_root && zig build" >&2
        exit 1
    fi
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
