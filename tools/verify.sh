#!/bin/bash
# Build the host-tools image and verify that the ~/.local/bin docker wrappers actually
# work.  Needs the Docker daemon running (the user starts it).
#
#   tools/verify.sh
#
# Exit 0 = every check passed.
#
# The image is defined outside the repository, next to the wrappers that use it; point
# HOST_TOOLS_DIR somewhere else if it does not live in the default place.
#
# Overrides: DOCKER, CROSSDEV_HOST_TOOLS_IMAGE, CROSSDEV_HOST_TOOLS_BUILD_ARGS,
#            HOST_TOOLS_DIR, PTY_RUN

set -u

image=${CROSSDEV_HOST_TOOLS_IMAGE:-host-tools}
here=$(cd -- "$(dirname "$0")" && pwd -P)
host_tools_dir=${HOST_TOOLS_DIR:-$HOME/.local/share/crossdev-host-tools}
docker=${DOCKER:-$(command -v docker || echo "$HOME/.docker/bin/docker")}
# Extra flags for `docker build`, e.g.
#   CROSSDEV_HOST_TOOLS_BUILD_ARGS="--build-arg ALPINE_VERSION=3.22"
build_args=${CROSSDEV_HOST_TOOLS_BUILD_ARGS:-}
# /tmp, not $TMPDIR: the wrapper only bind-mounts paths under $HOME or /tmp.
testdir=$(mktemp -d /tmp/crossdev-host-tools-test.XXXXXX)
cleanup() { # container-written files can need a nudge before /tmp's sticky bit lets go
    [ -n "${testdir:-}" ] || return 0
    chmod -R u+rwX "$testdir" 2>/dev/null
    rm -rf "$testdir" 2>/dev/null || { sleep 1; rm -rf "$testdir" 2>/dev/null; }
    return 0
}
trap cleanup EXIT

fail=0
check() { # check <label> <command...>
    local label=$1
    shift
    if "$@" > "$testdir/out" 2>&1; then
        printf 'PASS  %s\n' "$label"
    else
        printf 'FAIL  %s\n' "$label"
        sed 's/^/        /' "$testdir/out"
        fail=1
    fi
}

check_status() { # check_status <expected-status> <label> <command...>
    local want=$1 label=$2
    shift 2
    "$@" > "$testdir/out" 2>&1
    local rc=$?
    if [ "$rc" -eq "$want" ]; then
        printf 'PASS  %s\n' "$label"
    else
        printf 'FAIL  %s (wanted %s, got %s)\n' "$label" "$want" "$rc"
        sed 's/^/        /' "$testdir/out"
        fail=1
    fi
}

# --- helpers used as check targets ---
no_cr() { [ -z "$(tr -d -c '\r' < "$1")" ]; }
count_cr() { [ "$(tr -d -c '\r' < "$1" | wc -c | tr -d ' ')" = "$2" ]; }
host_owned() { [ "$(stat -f %u "$1")" = "$(id -u)" ]; }
make_xz() { # make_xz <plain> <xz-out>
    python3 -c 'import lzma,sys; open(sys.argv[2],"wb").write(lzma.compress(open(sys.argv[1],"rb").read()))' \
        "$1" "$2"
}
read_xz_with_python() { # read_xz_with_python <xz-in> <plain-expected>
    # Note: `xz -z` removes its input, so <plain-expected> must be a surviving copy.
    python3 - "$1" "$2" "$testdir/decoded" <<'PY'
import lzma, sys
data = lzma.decompress(open(sys.argv[1], "rb").read())
open(sys.argv[3], "wb").write(data)
sys.exit(0 if data == open(sys.argv[2], "rb").read() else 1)
PY
}

if [ ! -f "$host_tools_dir/Dockerfile" ]; then
    printf 'ERROR: no Dockerfile in %s -- set HOST_TOOLS_DIR\n' "$host_tools_dir" >&2
    exit 1
fi

printf '== image %s ==\n' "$image"
check "docker daemon reachable" "$docker" info
check "image build" "$docker" build -q -t "$image" $build_args "$host_tools_dir"

printf '== image contents ==\n'
# wget deliberately is not in the image: downloads go through fetch_get, which uses the
# platform's own curl (see src/fetch/_archive).  Alpine's base image still ships busybox
# wget, which does not implement the -U/-O semantics fetch_download expects, so nothing
# here may depend on a wget inside the container.
check "only the intended packages are installed" "$docker" run --rm "$image" \
    apk info -e dos2unix xz
check "wget is not installed in the image" "$docker" run --rm "$image" \
    sh -c '! apk info -e wget > /dev/null 2>&1'
check "required binaries present" "$docker" run --rm "$image" sh -c \
    'for b in dos2unix unix2dos mac2unix unix2mac xz unxz xzcat; do
         command -v "$b" >/dev/null || { echo "missing $b"; exit 1; }
     done'
size=$("$docker" image inspect -f '{{.Size}}' "$image" 2>/dev/null || echo 0)
case $size in ''|*[!0-9]*) size=0 ;; esac
printf 'INFO  image size: %s bytes (%s MB)
' "$size" "$((size / 1048576))"
check "image stays minimal (< 40 MB)" test "$size" -lt 41943040

printf '== dos2unix / unix2dos ==\n'
printf 'one\r\ntwo\r\nthree\r\n' > "$testdir/crlf.txt"
printf 'one\ntwo\nthree\n' > "$testdir/lf.txt"
cp "$testdir/crlf.txt" "$testdir/work.txt"

check "dos2unix converts in place" dos2unix "$testdir/work.txt"
check "no CR remains" no_cr "$testdir/work.txt"
check "LF bytes exact" cmp -s "$testdir/work.txt" "$testdir/lf.txt"
check "rewritten file is host-owned" host_owned "$testdir/work.txt"

check "unix2dos converts back" unix2dos "$testdir/work.txt"
check "CRLF bytes exact" cmp -s "$testdir/work.txt" "$testdir/crlf.txt"
check "3 CR bytes restored" count_cr "$testdir/work.txt" 3

# The two invocations fetch_tools makes for its SunOS / old-version sniff.
check "prereq probe: dos2unix /dev/null x3" dos2unix /dev/null /dev/null /dev/null
check "prereq probe: dos2unix --version" \
    sh -c "dos2unix --version < /dev/null 2>&1 | grep -q 'dos2unix '"

printf '== xz ==\n'
head -c 20000 /dev/urandom > "$testdir/payload"
check "fixture .xz made by python3 lzma" make_xz "$testdir/payload" "$testdir/payload.xz"

check "xz -dc decompresses to stdout" \
    sh -c "xz -dc '$testdir/payload.xz' | cmp -s - '$testdir/payload'"
check "xzcat decompresses to stdout" \
    sh -c "xzcat '$testdir/payload.xz' | cmp -s - '$testdir/payload'"
cp "$testdir/payload.xz" "$testdir/keep.xz"
check "unxz decompresses a file" unxz "$testdir/keep.xz"
check "unxz output exact" cmp -s "$testdir/keep" "$testdir/payload"

cp "$testdir/payload" "$testdir/toblock"
check "xz -z compresses a file" sh -c "xz -z '$testdir/toblock'"
check "xz -z output readable by python" read_xz_with_python "$testdir/toblock.xz" "$testdir/payload"

# The exact pipeline src/fetch/native_upx uses.
check "native_upx pipeline: xz -dc | tar" sh -c \
    "tar -cf '$testdir/t.tar' -C '$testdir' payload && \
     xz -z '$testdir/t.tar' && \
     xz -dc '$testdir/t.tar.xz' | tar -tf - | grep -q '^payload\$'"

# pty_run.py drives the project's own suites (examples/test_crossdev, src/cpmtest),
# which need a controlling terminal for emu2 and answers for the old compilers.  The
# default is this directory, the canonical copy; PTY_RUN points somewhere else.
pty_run=${PTY_RUN:-$here/pty_run.py}
check_status 7 "pty_run answers a (Y/N) prompt and keeps the child's exit code" \
    python3 "$pty_run" -- \
    sh -c 'printf "Stop DRC (Y/N)? "; read a; test "$a" = N || exit 9; exit 7'
check "pty_run returns 0 for a clean child" python3 "$pty_run" -- sh -c 'exit 0'
check_status 124 "pty_run does not answer a non-prompt read (deadline)" \
    python3 "$pty_run" --no-deadline 3 -- sh -c 'read x; echo "unexpected input: $x"'
check "pty_run gives the child a tty (emu2 needs /dev/tty)" python3 "$pty_run" -- \
    sh -c 'test -t 0 && test -e /dev/tty'

printf '\n'
if [ "$fail" -eq 0 ]; then
    printf 'ALL CHECKS PASSED (image %s)\n' "$image"
else
    printf 'SOME CHECKS FAILED\n'
fi
exit "$fail"
