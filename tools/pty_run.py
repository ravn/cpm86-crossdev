#!/usr/bin/env python3
"""
pty_run - run a command under a controlling terminal, answering its prompts.

Why this exists: bin/emu2 opens /dev/tty at startup (init_keyboard), so every step
that runs an emulated compiler/test dies with "error in init_keyboard[649] at open
TTY, Device not configured" when the agent starts it from a shell without a terminal.
As soon as it *does* have a terminal, the 1980s tools become interactive: DRC asks
"Stop DRC (Y/N)?", Turbo Pascal asks "Abort compilation (Y/N)?", and they block
forever. Piping answers into script(1) instead kills script with "write master:
Input/output error" once the child exits, which hides the child's exit status.

So: allocate a pty, forward its output, and answer only when the child has gone
quiet with a prompt at the end of its output. Anything else (a CP/M "A>" prompt, a
program reading a line of data) is left alone so it does not receive stray "N"s.

Usage:
    pty_run.py [--answer TEXT] [--answer-idle SEC] [--no-deadline SEC] -- CMD [ARGS...]

Exit status is the child's (124 if it never finished before --no-deadline).
"""

import os
import pty
import re
import select
import signal
import sys
import time

# Prompts the cpm86-crossdev tools actually print. Deliberately narrow: a bare "?"
# would match CP/M command echoes and make us type junk into a program.
PROMPT = re.compile(
    r"\((?:Y/N|Y/N/C|Yes/No|Y|N)\)\s*[?:]?\s*$"
    r"|(?:Continue|Overwrite|Abort|Stop|Delete|Replace|Confirm)[^\n]{0,40}\?\s*$",
    re.IGNORECASE,
)


def parse(argv):
    answers = ["N\n"]
    idle = 0.35
    deadline = 900.0
    cmd = []
    state = "opts"
    i = 0
    while i < len(argv):
        a = argv[i]
        if state == "opts" and a == "--":
            state = "cmd"
        elif state == "opts" and a == "--answer":
            i += 1
            answers = [argv[i]]
        elif state == "opts" and a == "--answer-idle":
            i += 1
            idle = float(argv[i])
        elif state == "opts" and a == "--no-deadline":
            i += 1
            deadline = float(argv[i])
        elif state == "cmd":
            cmd.append(a)
        else:
            sys.stderr.write("pty_run: unknown option %s\n" % a)
            return None
        i += 1
    if not cmd:
        sys.stderr.write("pty_run: usage: pty_run.py [options] -- CMD [ARGS...]\n")
        return None
    return answers, idle, deadline, cmd


def main():
    parsed = parse(sys.argv[1:])
    if parsed is None:
        return 2
    answers, idle, deadline, cmd = parsed

    pid, fd = pty.fork()
    if pid == 0:
        try:
            os.execvp(cmd[0], cmd)
        except OSError as exc:
            sys.stderr.write("pty_run: %s: %s\n" % (cmd[0], exc))
            os._exit(127)

    tail = b""
    last_output = time.monotonic()
    last_answer = 0.0
    started = time.monotonic()
    timed_out = False

    while True:
        now = time.monotonic()
        if now - started > deadline:
            timed_out = True
            break
        timeout = 0.2
        try:
            readable, _, _ = select.select([fd], [], [], timeout)
        except (OSError, ValueError):
            break
        if readable:
            try:
                data = os.read(fd, 4096)
            except OSError:
                break
            if not data:
                break
            try:
                os.write(1, data)
            except OSError:
                pass
            last_output = now
            tail = (tail + data)[-200:]
            continue
        # Child is silent: if it is sitting on a prompt, answer it.
        if now - last_output >= idle and now - last_answer >= idle:
            text = tail.decode("utf-8", "replace")
            tail = b""
            last_answer = now
            if PROMPT.search(text):
                try:
                    for ans in answers:
                        os.write(fd, ans.encode())
                except OSError:
                    break

    try:
        os.killpg(pid, signal.SIGKILL)
    except OSError:
        pass
    try:
        os.close(fd)
    except OSError:
        pass
    _, status = os.waitpid(pid, 0)
    if timed_out:
        sys.stderr.write("pty_run: deadline after %gs\n" % deadline)
        return 124
    if os.WIFSIGNALED(status):
        return 128 + os.WTERMSIG(status)
    return os.WEXITSTATUS(status)


if __name__ == "__main__":
    sys.exit(main())
