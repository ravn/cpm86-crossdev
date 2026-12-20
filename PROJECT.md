# PROJECT.md — cpm86-crossdev

Project-specific half of the agent brief. [AGENTS.md](AGENTS.md) holds the
cross-project working rules; this file holds what's true for *this* repository.

Read before changing anything: [README.md](README.md) (tool matrix, Script Mapping,
platform notes) and [DEVEL.md](DEVEL.md) (layout, fetcher/wrapper recipes, `EMU2_*`
variables, "adding a new tool" checklist, emulation tiers).

---

## What this repo is

A reproducible **cross-development environment for CP/M-86 and MS-DOS**: shell
fetchers download and patch historical compilers, assemblers, packers and emulators,
stage them under `share/`, compile a handful of native helpers into `bin/`, and expose
every tool as a host command (`aztec43_acc`, `pcdev_rasm86`, `cpm86_asm86`, `emu2`,
`tnylpo`, …). Host code is **POSIX `sh` scripts plus C**; there is no application
runtime, no package manager, and no build system at the project root.

Own code (scripts, wrappers, native helpers) is MIT — [LICENSE.md](LICENSE.md). The
tool payloads are third-party; see *Licensing traps* below.

## Layout (only the parts you will touch)

| Path | Role |
|---|---|
| `fetch_tools` | Runs every fetcher in `src/fetch/` in fixed order; each in its own `env -i sh -c` subshell; logs to `fetch-YYYYMMDD-HHMMSS.log` at root; finishes by making `share/` files read-only (`chmod a=rX`) |
| `clear_tools` | Deletes generated trees; **keeps `archive/`** |
| `refresh_tools` | `clear_tools` + `rm -rf archive` + `fetch_tools` (full redownload) |
| `check` | Runs both test suites under `tools/pty_run.py` — the controlling terminal the CP/M-86 tools require (see *Setup, build, test*); `--fetch` prepends `./fetch_tools` |
| `src/fetch/` | One POSIX-sh fragment per tool, named `cross_<tool>` (emulated payload -> `share/`) or `native_<tool>` (host binary -> `bin/`); `_archive` provides `fetch_get` |
| `src/<tool>-patch/`, `src/tools/`, `src/aztec43-acc/` | Patches, build recipes, native helper C sources |
| `src/drpackages`, `src/drtools`, `src/mstools`, `src/turbo`, `src/inteltools` | Third-party binaries **intentionally committed in-tree** |
| `share/` | Staged tool trees resolved by wrappers at runtime (gitignored) |
| `archive/` | Persistent download cache + native build trees (gitignored, never removed by `clear_tools`) |
| `bin/` | Tracked wrapper scripts; native binaries land here too but are gitignored |
| `examples/` | Sample sources, the `Makefile` test harness, `test_*` scripts, and the committed `.rsp` golden files |
| `tools/` | Host-side helpers, the only place scripts may live: `pty_run.py` (expect-style pty runner used by `check`), `verify.sh` (builds and checks the Docker wrapper image), `run.sh` + `Dockerfile` (the Linux-only binary wrappers) and `timeout.c` (source of `~/gnu/bin/timeout`). Not to be confused with `src/tools/`, which holds CP/M tools built into `bin/` |
| `docs/` | Per-tool references (`asm/`, `aztec43/`, `cbasic/`, `drc/`, `f77/`, `mtpas/`, `pli/`, `xlt86/`, `debug/`) and `manuals/` |
| `local/` | Gitignored personal scratch — put experiments here |
| `docker/Dockerfile` | Container build (`docker build -t cpm86:latest -f docker/Dockerfile .` from the root) |

## Setup, build, test

```sh
./fetch_tools                      # download + patch + build the whole toolchain
export PATH="$(pwd -P)"/bin        # required before any wrapper or make invocation
./clear_tools                      # wipe generated trees, keep archive/
ARCHIVE_FIRST=1 ./fetch_tools      # rebuild offline from archive/ only
```

`fetch_tools` refuses to start unless these are on `PATH` (hard check in the script,
`FIND_COMMAND_FATAL=1`): make (`gmake` preferred), a C compiler, `cmake`, `dos2unix`,
`git`, `gzip`, patch (`gpatch` preferred), `python3`, `screen`, `shasum`, `tar`,
Info-ZIP `unzip`, `xz`. Downloads go through `fetch_get`, which needs **`curl` (preferred)
or `wget`** — `fetch_tools` aborts if neither is on `PATH`. It also warns and continues if
`patch` is not GNU patch or `dos2unix` is the SunOS variant. The check does **not** cover
`unix2dos`, which `src/aztec43-patch/unpack` also calls when normalising the Aztec 4.3
`.arc` sources — the two always ship together, so providing one means providing both (see
Platform notes for what this host lacks).

`fetch_tools` touches the network, is long-running, and rewrites `share/`. It is
idempotent through per-fetcher sentinel checks, so **don't rerun it casually** — rerun
the specific fetcher you changed, or `ARCHIVE_FIRST=1` when the cache is warm.

It needs a terminal too: `cross_aztec43` and `cross_ports` compile through `aztec43_acc`
(an emu2 program) and `native_emu2` runs its own self-test, so from a terminal-less shell
(an agent shell) run `python3 tools/pty_run.py -- ./fetch_tools`. Without a pty
`cross_ports` stops at the first `.c` with `error in init_keyboard[649] at open TTY`
followed by `acc: backend failed: D:\bin\cc.exe (status 1)`; the run looks fine until then
because every fetcher before it is cached.

Tests live in `examples/` and are driven by `examples/Makefile`:

```sh
cd examples && ./test_crossdev     # canonical full run: make -j 1 clean all, then make test
make -C examples test              # test-8086, test-8080, test-lbr, test-misc, test-negative
make -C examples test-aztec        # targeted tool suites also exist:
                                   # test-asm86 test-rasm86 test-msc test-pli test-plm
                                   # test-basic test-drc test-pascal test-asm test-8080
```

Run them from `examples/` (or with `PATH` already containing `./bin`) — the Makefile
calls the wrappers by bare name.

**Always run the suites with a pty helper — `./check` does it for you.** Plain
`./test_crossdev` dies at the first Turbo Pascal example (`pcdev_tp3` → `emu2: error in
init_keyboard[649] at open TTY`), but the examples before it passing headless means
nothing — the CP/M-86 programs assume they are on a terminal and differ only in whether
they notice (see Platform notes). Wrapping in `script(1)` is not enough either: it hangs
at `Stop DRC (Y/N)?`.

```sh
./check           # examples/test_crossdev + src/cpmtest, each under tools/pty_run.py
./check --fetch   # the same, preceded by ./fetch_tools under the pty with ARCHIVE_FIRST=1
```

`--fetch` is opt-in: it is the slow stage, it rewrites `share/`, and `ARCHIVE_FIRST=1`
makes it fail fast rather than download, so a cold cache must be warmed with
`./fetch_tools` on its own. Its pty deadline is 3600 s; override with
`CHECK_FETCH_TIMEOUT`.

For one suite only, call the helper directly — it allocates a pty, answers a real
`(Y/N)?` prompt only after the child has gone quiet, and returns the child's exit status
(124 on its own deadline):

```sh
cd examples && python3 ../tools/pty_run.py -- sh test_crossdev
cd src/cpmtest && PATH="$PWD/../../bin:$PATH" python3 ../../tools/pty_run.py -- make clean test
```

Verified 2026-12-19 on this host: exit 0, including `test-negative`, whose
`ERR: cpm86_asm86: fatal assembly error(s) detected; removing badasm86.h86` and
`ERR: cpm86_gencmd: fatal error detected; removing badgencm.cmd` lines are the expected
output (the tools must reject those inputs). `src/cpmtest` runs 42/42 the same way.
A complete `./fetch_tools` run also passes on this host (exit 0, every fetcher ok, 149
entries in `bin/`); the `fetch-YYYYMMDD-HHMMSS.log` at the root is the evidence to compare
a later run against.

**Golden files are `.rsp` and they self-bless.** `examples/test_emu2`, `test_misc` and
`test_lbr` diff each tool's output (CR-stripped) against `examples/<name>.rsp`, and when
the `.rsp` is *missing* they write it and print `BLESSED`. Consequences:

- A run after `rm examples/foo.rsp` "passes" while silently re-recording expectations.
  Never treat a blessing as verification — read the new `.rsp`, and review the diff
  (`git diff examples/foo.rsp`) before committing.
- The failing-test-first rule works here: add the new case, confirm it fails against the
  existing `.rsp` (or that the missing-output case errors), then bless.
- 53 `.rsp` files are currently tracked; they are expectations, not build output.

**There is no CI in this repository** (no `.github/`, no workflow files). Nothing gates
a change automatically: a green claim is only as good as the `make` you ran locally and
can show output for.

## Verification oracles (this project's version of "ground truth")

- `emu2` (DOS/CP/M-86) and `tnylpo` (CP/M-80) are the harnesses the tests trust. They are
  emulators — treat their behaviour as the thing that can also be wrong (see the Surprise
  tripwire in AGENTS.md: prove your own program before debugging the emulator).
- `bin/cpm86` is a reverse-engineered CP/M-86 emulator built with Aztec C. Per README it
  "should not be relied on fully"; don't use it as ground truth for CP/M-86 semantics.
  For real CP/M-86 behaviour the documented choice is PCE (http://www.hampa.ch/pce/),
  which is not wired into this repo.
- `CPM86_EOF=1` makes `cpm86` pad the last record with `EOF` instead of `NULL`. Handy for
  text, **not** real CP/M-86 behaviour — it must not be set in a run you call a reference.
- Semantic questions (BDOS calls, FCB layout, OMF-86 formats) have references in
  `docs/` and the links at the end of DEVEL.md — check them before concluding a tool is
  misbehaving.
- **Docs and manuals are already in the repo.** `docs/manuals/` holds the DR C programming
  manual (PDF + txt), `docs/*/` holds per-tool references. Search the whole repo before
  downloading any manual or archive from cpm.z80.de or elsewhere.

## Script conventions (violating these breaks idempotency or offline builds)

Fetchers (`src/fetch/`) — full rules in DEVEL.md §"Rules and conventions":

- `#!/bin/sh`, absolute paths built from `$root`; never `cd` then use relative paths.
- Guard every action with `if [ ! -f … ]` / `[ ! -d … ]` so reruns are no-ops.
- Downloads go through `fetch_get` (from `src/fetch/_archive`) — **never** bare `curl` or
  `wget`; it provides the `archive/` cache and `ARCHIVE_FIRST`.
- Extract into `$root/archive/temp-<tool>` with `trap 'rm -rf "$tmp"' EXIT`; source/build
  trees live under `archive/`, never at the project root; strip `.git` after cloning.
- Stage payloads into `share/<subdir>/` and `chmod 644` them; **never write into `bin/`**
  from a fetcher. `${MAKE:-make}`, never bare `make`. No `exit 0`.
- Register new fetchers in `fetch_tools` (`run_fetcher <name>`, after dependencies) and,
  if they stage a `share/` subtree, in `clear_tools`.

Wrappers (`bin/`) — pick a pattern from DEVEL.md §"Writing a wrapper" (native pass-through,
DOS `.exe`/`.com` under `emu2`, DOS with compiler env such as `CLIB`/`INCLUDE`/`CCTEMP`,
CP/M-86 `.cmd` direct or inside `cpm86.exe`, CP/M-80 `.com` under `tnylpo`, multi-pass
compiler). Track them in git and `chmod +x`. Keep the trailing blank-line-on-no-args block
that older wrappers use.

**Emulation tiers** — when several tools can do the job, use the lowest number
(README §"Script Mapping"): 1 native · 2 DOS under `emu2` · 3 CP/M-86 under `emu2` ·
4 CP/M-80 under `tnylpo` (legacy fallback only). E.g. `cpm86_asm86` (tier 3) over
`cpm_asm86` (tier 4); `cmdinfo` (tier 1) over any DOS wrapper.

## What must not be committed

`archive/`, `share/`, `local/`, `*.log`/`*.out`, build products (`*.o`, `*.obj`, `*.lib`,
`*.map`, `*.lst`, `*.zip`, …) and the generated native binaries in `bin/` are already
gitignored — don't add them with `-f`. Note `.gitignore` carries deliberate exceptions
(`!**/drc.err`, `src/mspackages/msc51/*.err`, the committed negative-test fixture
`examples/badgencm.h86`); don't tidy those away.

## Licensing traps

Third-party payloads carry their own licenses (README §"License Considerations"): MIT
MS-DOS tools, GPL-2.0 emu2, BSD tnylpo/NASM, freeware Aztec/PKLITE, DR/Caldera
open-source for the DR tools — and several marked **Unclear ⚠️**: M2CBASIC, Intel
PL/M-86 3.30, PolyPascal-86, Micro Focus COBOL, TDL BASIC. Ask me before adding a new
upstream download, re-hosting a binary, or changing what's committed in
`src/drpackages|drtools|mstools|turbo|inteltools`.

## Platform notes

README's tested list is **IBM AIX 7.2+, GNU/Linux, NetBSD, FreeBSD, OpenBSD, OpenIndiana,
Solaris 11.4 SRU 81+** — macOS is not in it (known), so a macOS-specific fetch/build
failure is not by itself an upstream bug. Solaris/OpenIndiana need `gtar` plus a
user-supplied `dos2unix` on `PATH`; AIX needs `CC=gcc-13 CXX=g++-13`; the UPX 5.2.1
workaround is documented in README §"IBM AIX notes".

**Host (macOS, as of 2026-12):** the compiler-side prerequisites exist (`clang`/`cc`,
BSD `make` and `patch`, `cmake`, `python3`, `screen`, `shasum`); BSD `make`/`patch`
satisfy the `gmake`/`gpatch` checks and have not caused problems (they only cost a
warning plus a 5 s pause per `fetch_tools` run). The executables the `fetch_tools`
prereq gate could not find were `dos2unix`/`unix2dos` and `xz`. Downloads go through
`curl`, which macOS supplies natively, so `wget` is not needed anywhere (`fetch_get` falls
back to it only if `curl` is absent): the i386 2009 `wget` and `xboard` left over from an
old system were deleted from `~/gnu/bin`, and `wget` was dropped from the wrapper image
along with its `~/.local/bin` symlink. `timeout` is not in the
gate's list but is needed later by `src/cpmtest/Makefile`. There is
**no Homebrew and none is wanted**; tools the user installs himself live in
`~/.local/bin` (cpmtools, cmake, ninja, avr-*) or `~/gnu/bin`, and heavier toolchains have
historically gone through Docker or been written in Python rather than packaged. Any
install to satisfy the `fetch_tools` check must go through those directories.

**`timeout` must be native, not a Docker wrapper.** `src/cpmtest/Makefile` runs each
CP/M-86 test as `timeout -s KILL -k 1 5 <emu> ./cmd`, and the child has to execute on
the host as a Mach-O binary. `~/gnu/bin/timeout` is built
from `tools/timeout.c` (`cc -O2 -Wall -o ~/gnu/bin/timeout tools/timeout.c`); it
implements the GNU subset used here (`-s/--signal`, `-k/--kill-after`,
`s`/`m`/`h`/`d` suffixes), kills the child's whole process group and returns the GNU
codes 124 (deadline), 137 (needed `-KILL`), 125/126/127.

**Docker:** the CLI is installed (`~/.docker/bin/docker`) but the daemon runs **only when
the user starts it**. Never try to start it yourself and don't assume `docker` works —
when you need it, ask the user to start it.

**Nothing of this project lives outside the repository.** Every script and source this setup
needs is under `tools/`; `~/.local/bin` holds only symlinks into it, and
`~/.local/share/crossdev-host-tools/` is empty (left in place — deleting directories on the
host is the user's call). The standing rule is in AGENTS.md, "Shell & filesystem safety".

**The Linux-only binaries are supplied by Docker wrappers.** Downloads are not among them:
`fetch_get` prefers the platform's own `curl`, so `wget` was dropped from the image and its
wrapper symlink removed. `dos2unix`, `unix2dos`,
`mac2unix`, `unix2mac`, `xz`, `unxz`, `xzcat` are symlinks in `~/.local/bin`
pointing at `tools/run.sh` in this repository, which runs them in the Alpine
image `host-tools` (built from `tools/Dockerfile`:
`docker build -t host-tools <repo>/tools`; `ARG ALPINE_VERSION=3.20`,
two packages — `dos2unix`, `xz` — 14 MB). The runner resolves the docker CLI
itself, keeps `$0` as the in-container command, bind-mounts the directories of
absolute operands **at the same absolute path** (so `"$@"` passes through verbatim), and
refuses to mount anything outside `$HOME`, `/tmp` and `$TMPDIR` — that guard matters
because the `fetch_tools` probe calls `dos2unix /dev/null /dev/null /dev/null`, and
mounting host `/dev` over the container's would break the image. Relative operands need no
extra mount since `$PWD` is always mounted, and non-existent absolute paths (a
`dos2unix` operand in a directory the fetcher has not created yet) walk up to
the nearest existing directory. Container writes land as the host uid, so the fetchers'
`mv -f file.part file` works. Overrides: `CROSSDEV_HOST_TOOLS_IMAGE`,
`CROSSDEV_HOST_TOOLS_MOUNTS` (space-separated dirs), `DOCKER`.

Once Docker is up, `tools/verify.sh` builds the image and checks the round-trips; it builds
from its own directory, which is where `Dockerfile` and `run.sh` live. Until the image exists the wrappers exit 1 with the build
command
printed. It checks the `xz -dc | tar` pipeline `src/fetch/native_upx` uses, that the image
really has no `wget` package, and the two probe invocations the
prereq gate makes. It covers `pty_run.py` too — that a `(Y/N)?` prompt is answered *and*
the child's own exit status survives (7), that a clean child returns 0, that a program
reading data hits the deadline (124) instead of being fed `N`, and that the child really
gets a tty. Run it after any change to the Dockerfile, `run.sh` or `pty_run.py`; 27 checks
pass as of 2026-12-19. Its `check` helper requires exit 0, so a case whose *correct*
answer is nonzero (7, 124) has to use the `check_status <expected> <label> <cmd…>` helper
instead. Note that the prereq gate only
*warns* (and sleeps 5 s) when its `dos2unix` probes fail — it aborts only if the
executable is missing from `PATH` entirely, so a broken wrapper surfaces much later, inside
`src/fetch/cross_aztec43` (`set -e`). Alpine's base image still ships busybox
`wget`, which does not implement the `-U`/`-O` semantics `fetch_download` expects, so
nothing may depend on an in-container `wget`; `tools/verify.sh` asserts the package stays
out of the image.

**Controlling terminal vs. interactive prompts.** Two host facts collide on macOS:
`bin/emu2` opens `/dev/tty` at startup (`init_keyboard`), so without a controlling
terminal every emulated step dies with `error in init_keyboard[649] … Device not
configured`; but as soon as there *is* a terminal, the 1980s tools go interactive —
`drccpm_cc` asks `Stop DRC (Y/N)?`, `pcdev_tp3` asks `Abort compilation (Y/N)?` — and
block forever. This is a property of the CP/M-86 tools, not of macOS: they have never run
in the background. Root cause in `archive/emu2`: `init_keyboard()` (src/keyb.c) is called
lazily from `kbhit()` and reports a failed `open("/dev/tty")` through `print_error()`,
which is `NORETURN` + `exit(EXIT_FAILURE)` (src/dbg.c) — so no terminal is fatal, not a
warning. No environment variable avoids it — `EMU2_KBHIT_CALLS`/`_TIME`/`_SLEEP` only tune
polling, and `suspend_keyboard()` is internal (called from dos.c). The emulator *can* run
without a terminal: the CP/M-86 `.cmd` path polls `STDIN_FILENO` directly (src/cpm86.c:1802)
and the DOS path checks whether stdin is a console before touching the keyboard layer
(`char_pending()`, src/dos.c:1156). A program could in principle be insulated from the
physical terminal the way MP/M-86 and Concurrent CP/M-86 insulate it — BDOS attaches the
job's console and queues the job until it owns it (see the next paragraph) — but emu2 has
none of those console calls (146 / 147 / 148 / 149 / 153 / 162). The only MP/M-era
functions it implements are 143 `P_TERM`, 47 `P_CHAIN` and 59 `P_LOAD`, which are process
control and loading, not console I/O; anything else logs `CP/M BDOS n: UNIMPLEMENTED`. So
whether a given program lands on a stdin path or on the BIOS keyboard is per-program luck and
invisible from the outside. A headless run that happens to finish therefore proves
nothing: `make test-drc` — which goes through the CP/M-86 `.cmd` path — passes from
`/dev/null` in 0.05 s with byte-identical `.obj`/`.lst`, while `pcdev_tp3` exits at once.
**Operating rule: give CP/M-86 programs a terminal, always** (use `pty_run.py`) and do not
accept headless output as a result.
`fetch_tools` launches each fetcher with stdin from `/dev/null` and no terminal, which
suits everything except those that need `/dev/tty` (`native_emu2`'s self-test, and
`cross_aztec43`/`cross_ports`, which compile through `aztec43_acc`) — hence the
`python3 tools/pty_run.py -- ./fetch_tools` form above. The wrappers themselves,
`timeout` included, never touch `/dev/tty`, so wrapping them in a pty costs nothing.
`script(1)` is not a fix for the test suites — the child inherits the pty as stdin, so
the prompts never see EOF; and `yes N | script …` ends with `write master:
Input/output error`, which replaces the child's exit status. Use
`tools/pty_run.py` instead (what `./check` uses): it allocates a pty via `pty.fork()`,
forwards output, and answers `N` only when the child has gone quiet with a `(Y/N)?`-style
prompt, so a CP/M `A>` prompt or a program reading data is left alone. It returns the
child's exit status (124 on its own deadline). `tools/verify.sh` covers its four behaviours
and defaults `PTY_RUN` to this very copy.

**Which OS a program thinks it is running under.** Programs ask with BDOS function 12
(*Get Version Number*), and the answer changes which code they take, so a pass/fail result
can hinge on it. emu2's CP/M-86 tier replies `0x0031` (CP/M-86 v3.1) by default;
`EMU2_CPM_VER="2.2"` / `"3.1"` overrides it, and the reported version also switches LRBC
handling on at `>= 0x30` (src/cpm86.c:108-177, replied at cpm86.c:1416). The reply is
packed as two nibbles, so **BH is always 0** — and BH is the OS-type discriminator DR's own
runtime uses: `src/drpackages/drc86dos/startup.a86` (module `M.INIT.OS`, same probe in
`drc86cpm/startup.a86`) calls BDOS 12 and branches on BH — 0 = CP/M-86, 1 = MP/M-86,
0x14 = CCP/M-86 — filling the public globals `_os_version` (22h / 23h / 24h, 0 =
unrecognised) and `_os_ability`: 8000h multi-user, 4000h multi-tasking, 2000h multi-sector
I/O, 1000h date/time, 0800h networking, 0400h *can find its own .CMD file name*, 0200h
8087 present. Neither symbol is in the shipped headers, so it is a runtime-internal
contract. The bits are load-bearing: with `multitasking` set the startup assumes other
jobs can interfere and probes for a foreign 8087 emulator (startup.a86:1754), and the
MP/M/CCP/M branches clear `cmdname` because those systems have no `.CMD` files. Other
payloads gate on version too — `src/drpackages/drplicpm/cpmdio.a86` aborts with
`Later CP/M or MP/M Version Required`. For C-library semantics the local authority is
`docs/manuals/DRI_C_Programming_86.txt`, which documents `isatty(fd)` returning 1 when the
descriptor is attached to `CON:` — DRI did give programs a way to ask; whether they use it
is up to them. Note that emu2 deliberately maps a few MP/M-era calls onto single-user
equivalents (143 `P_TERM` behaves exactly like function 0; without it, transients such as
`DIR` ran off the end of their code into a NOP-sled), so a program making such a call is
not evidence that it needs MP/M.

**How the console actually works (DRI manuals).** Checked against DRI's own guides —
*MP/M-86 Programmer's Guide* (Sep 1981, Table L-1 and Figure 6-16), *MP/M-86 User's Guide*
(Sep 1981), *Concurrent CP/M-86 Programmer's Guide* (Sep 1982), *Concurrent CP/M 3.1
Reference Guide* (PN 1034-2023) and *User's Guide* (PN 1034-2003) — plus the C/86 guide
already in `docs/manuals/`:

- Console I/O is **always OS-mediated**, never a raw port. On MP/M-86/CCP/M-86 every
  character device has a **CCB** (character/console control block) holding its *current
  owner* plus a priority-ordered queue of **Process Descriptors**; each PD carries the CCB
  index of its job's default console (`CNS`) and list device. BDOS function 1 (console
  input) internally performs *Attach Console* (146) and **suspends the job until it owns
  the console**; functions 2 and 3 do the same ownership check. On a real MP/M a program
  that wants the keyboard therefore *waits* instead of dying — which is the substance of
  the rule above: the program is not expected to know anything about the terminal.
- Documented console calls: 146 Attach, 147 Detach, 148 Set Console, 149 Assign Console
  (DX = ACB), 153 Get Console Number, 162 Conditional Attach; 156 Return PD Address, 154
  System Data Address. The **ACB** is `CNS | MATCH | PD` plus an 8-byte process name.
- Backgrounding at user level is `TD` (CTRL-T) / `ATTACH`: a detached job that needs no
  console simply runs to completion, one that needs it waits in the CCB queue. Concurrent
  CP/M 3.1 adds foreground (switched-in) and background (switched-out) **virtual consoles**
  with `VCMODE DYNAMIC|BUFFERED` — a switched-out console's output goes either to a finite
  memory ring (output may be lost) or to a buffer file on the temporary drive (the job is
  suspended if that disk fills).
- Single-user CP/M-86's documented non-interactive route is **IOBYTE CONSOLE = 2 (`BAT:`)**
  — reader as console input, list device as console output — although the System Guide
  notes that no CP/M-86 utility uses IOBYTE except PIP and STAT. Note the trap: BDOS
  functions 7/8 (Get/Set IOBYTE) are marked *not supported under MP/M-86*, so
  IOBYTE-aware programs break precisely where the console is properly abstracted.
- At C level the answer to "am I on a terminal?" is binary: `isatty(fd)` returns 1 only if
  the descriptor is attached to `CON:`, and `ttyname(fd)` returns `"CON:"` or NULL (C/86
  Guide pp. 3-33 and 3-62; locally `docs/manuals/DRI_C_Programming_86.txt:3653-3680` and
  `:5015-5045`). Verified in this toolchain by `examples/ttydrc.c` (in `DRC_CMDS`, run by
  `make test-drc`): both symbols are in the CLEAR library `share/drc86cpm/clears.l86`, but
  **no DRC header declares them** — `share/drc86cpm/stdio.h` only has `fileno()` — so the
  program must supply its own `extern` prototypes; under `emu2` on a pty fd 0/1/2 report
  `isatty=1 ttyname=CON:` and an unopened fd reports `isatty=0 ttyname=(null)`.
  The CLEAR library has no `ioctl`, `stty` or `gtty`, and no DRI document
  tells a program what to do with the answer. There is **no console "characteristics
  word"** in any CP/M-86/MP/M-86 document read — CP/M *Plus* has an SCB holding console
  characteristics (function 49), but that is the CP/M-80 product — and the CP/M-86 FCB has
  no characteristics field at all (`share/drplicpm/fcb.dcl`).
- **Terminology warning:** `$CON$$`, `$CCBD$`, `CCBD`, `JOB$$`, `PROCESS$$`, `$ASNCON` and
  `$RELCNB` appear in **none** of those manuals (they look like a conflation with CP/M-80
  MP/M's `$`-prefixed BDOS mnemonics). DRI's words are CCB/LCB, ACB, PD and SCB. Do not
  design anything around the `$`-names.
- **Nomenclature:** there is no "CP/M-86 3.x" and no "CP/M-86 Plus" — *CP/M Plus (CP/M
  Version 3)* is the CP/M-80 product. The 8086 line is CP/M-86 1.0/1.1 → MP/M-86 →
  Concurrent CP/M-86 (1982) → Concurrent CP/M 3.1 (1984) → Concurrent DOS 86 5.0 →
  Concurrent DOS 386. `22h = CP/M-86 v2.2` is attested in-tree by the C runtime above; the
  bitsavers manuals cover releases 1.0 and 1.1. So emu2's default "3.1" and its comments
  about "CP/M-86 v4" are labels with no documented CP/M-86 product behind them — treat
  them as emu2's own dialect, not as a target to match.
- **Repo doc bug:** `src/cpmtest/bdos-test-suite-plan.md:106` dismisses "All MP/M-only —
  ❌ not implemented in emu2". Both halves are wrong for 47 `P_CHAIN`, 59 `P_LOAD` and 143
  `P_TERM`: emu2 implements all three (src/cpm86.c), and the Concurrent CP/M 3.1 Reference
  Guide shows 47/59 to be ordinary CP/M-86 functions merely re-labelled with the `P_`
  prefix. The genuinely MP/M-only band is about 128–164: the `M_`/`MC_` memory calls, 131
  POLL, 132/133 flags, the `Q_` queue calls (134–140), 141 DELAY, 142 DISPATCH, process
  control (143–145), the console calls above, 150 P_CLI, 151 P_RPL, 163 MPM version.
- emu2's own provenance is in `archive/emu2/README.md`: it is `johnsonjh/emu2-cpm86`,
  derived from `dmsc/emu2`. Quote wording from the scanned MP/M-86 guides with care — those
  pages were read through OCR.

**Do not modify emu2.** The emulator is vendored under `archive/emu2` and is upstream
code; any change there is ours to maintain forever. Extending it to *simulate* MP/M-86 or
Concurrent CP/M-86 was considered and rejected: genuine CCP/M means concurrent jobs
(`P_CREATE`, `P_PRIORITY`, `P_RPL`), a scheduler, queued console ownership (CCB owner plus
a queue of Process Descriptors), the `Q_` queue/semaphore calls and the console
attach/detach/assign set — none of which emu2 has. Reporting a
fake version instead — the BH values above — would only make OS-aware programs lie to
themselves: they would then issue MP/M calls that land on `bdos_ret(0xFF)` and fail
silently, and setting `multitasking` would newly enable the foreign-8087 probe described
above. emu2 cannot claim those OS's as things stand anyway, since it packs only the low
byte's nibbles (src/cpm86.c:154). The terminal requirement is a
host-side constraint; keep the workaround in host-side tooling (`pty_run.py`) and leave
the emulator alone.

## Conventions observed in history

Default branch `main`. Remotes: `origin` = `ravn/cpm86-crossdev` (SSH, your fork),
`upstream` = `tsupplis/cpm86-crossdev` (HTTPS, the upstream project); the normal flow is
`git fetch upstream` then merge `upstream/main`, as the history's
"Merge branch 'tsupplis:main' into main" commits show. Commit subjects are
short, lowercase, imperative, no `feat:`/`fix:` prefixes (e.g. "increase precision of
mlib and strtod on very small numbers"). Match that style; keep the 50/72 wrap.
