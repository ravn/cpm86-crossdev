#!/bin/bash
# Docker wrapper for host binaries this Mac doesn't have (dos2unix, unix2dos, xz, ...).
# Symlinked from ~/.local/bin: the symlink name is the command run inside the container.
#
# Image build (needs the Docker daemon running -- the user starts it):
#   docker build -t host-tools <repo>/tools        (or just run tools/verify.sh)
#
# Overrides: CROSSDEV_HOST_TOOLS_IMAGE (default "host-tools"), DOCKER (docker CLI path).

set -u

prog=${0##*/}
here=$(cd -- "$(dirname "$0")" && pwd -P)
image=${CROSSDEV_HOST_TOOLS_IMAGE:-host-tools}
# fetch_tools runs fetchers with `env -i` (it does pass HOME, but don't rely on it).
home=${HOME:-/Users/$(whoami)}

# --- locate the docker CLI (it is not always on PATH for non-login shells) ---
docker=${DOCKER:-}
if [ -z "$docker" ]; then
    docker=$(command -v docker 2>/dev/null) || docker=
fi
if [ -z "$docker" ]; then
    for candidate in "$home/.docker/bin/docker" \
                     /Applications/Docker.app/Contents/Resources/bin/docker \
                     /usr/local/bin/docker; do
        if [ -x "$candidate" ]; then
            docker=$candidate
            break
        fi
    done
fi
if [ -z "$docker" ]; then
    echo "$prog: docker CLI not found; cannot run this tool" >&2
    exit 127
fi

# The daemon only runs when the user starts it, so report instead of trying to fix it.
if ! "$docker" info >/dev/null 2>&1; then
    echo "$prog: Docker daemon is not running -- start it (open -a Docker) and rerun" >&2
    exit 1
fi

# A missing image is the other common failure; name the exact build command.
if ! "$docker" image inspect "$image" >/dev/null 2>&1; then
    echo "$prog: image '$image' is missing -- build it with:" >&2
    echo "    docker build -t $image $here" >&2
    echo "  (or run $here/verify.sh)" >&2
    exit 1
fi

# --- mounts: operand directories, at the same absolute path ---
# Same-path mounts let relative and absolute paths resolve unchanged inside the
# container, so "$@" can be passed through verbatim. Mounting is deliberately
# restricted: shadowing container paths like /dev or /usr would break the image
# (the fetch_tools prereq check passes /dev/null to dos2unix).
mounts=(-v "$PWD:$PWD")
seen=" $PWD "
refused=" "

is_allowed_dir() {
    case $1 in
        /|/bin|/etc|/lib|/private|/sbin|/sys|/usr|/var|/dev|/proc) return 1 ;;
    esac
    case $1 in
        "$home"/*|/tmp|/tmp/*) return 0 ;;
    esac
    # macOS puts $TMPDIR outside $HOME (/var/folders/...); tools commonly work there.
    if [ -n "${TMPDIR:-}" ]; then
        case $1 in
            "${TMPDIR%/}"|"${TMPDIR%/}"/*) return 0 ;;
        esac
    fi
    return 1
}

add_dir() {
    local dir=$1
    case $seen in *" $dir "*) return 0 ;; esac
    [ -d "$dir" ] || return 0
    if ! is_allowed_dir "$dir"; then
        case $refused in *" $dir "*) return 0 ;; esac
        refused="$refused$dir "
        echo "$prog: refusing to bind-mount $dir (outside \$HOME)" >&2
        return 0
    fi
    seen="$seen$dir "
    mounts+=(-v "$dir:$dir")
    return 0
}

add_dir /tmp

# Extra mounts the caller needs that this heuristic cannot see:
#   CROSSDEV_HOST_TOOLS_MOUNTS="/some/dir /other/dir"
if [ -n "${CROSSDEV_HOST_TOOLS_MOUNTS:-}" ]; then
    for dir in $CROSSDEV_HOST_TOOLS_MOUNTS; do
        add_dir "${dir%/}"
    done
fi

# Only absolute operands need their own mount; relative ones live under $PWD,
# which is always mounted. The operand itself often does not exist yet (`wget -O
# some/file.part`, `xz -z file`), so walk up to the nearest existing directory --
# src/fetch/cross_m2cb cd's into archive/temp-m2cb and downloads into archive/.
for arg in "$@"; do
    case $arg in
        /*) ;;
        *) continue ;;
    esac
    case $arg in
        /dev|/dev/*) continue ;;
    esac
    dir=$(dirname -- "$arg")
    while [ "$dir" != "/" ] && [ ! -d "$dir" ]; do
        dir=$(dirname -- "$dir")
    done
    add_dir "$dir"
done

exec "$docker" run --rm -i \
    --user "$(id -u):$(id -g)" \
    "${mounts[@]}" \
    -w "$PWD" \
    "$image" "$prog" "$@"
