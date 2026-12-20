/*
 * isatty() / ttyname() under DRC.  Both live in share/drc86cpm/clears.l86
 * (the CLEAR library) but DRC ships no header that declares them --
 * share/drc86cpm/stdio.h only has fileno() -- so the prototypes are ours.
 * Documented semantics, DRI C Programming for CP/M-86 pp. 3-33 and 3-62:
 * isatty() returns 1 only when the descriptor is attached to CON:, and
 * ttyname() then returns "CON:" (NULL for anything else).
 */
#include <stdio.h>

extern int isatty();
extern char *ttyname();

/* 0/1/2 are CON: when emu2 runs us on a terminal; 99 is not open, which is
   the control that catches a library answering "yes" to every descriptor. */
static int probes[] = {0, 1, 2, 99};

main(argc, argv)
    int argc;
    char **argv;
{
    int i;
    int fd;
    int t;
    char *name;

    for (i = 0; i < 4; i++) {
        fd = probes[i];
        t = isatty(fd);
        name = ttyname(fd);
        printf("fd %d isatty=%d ttyname=%s\n", fd, t, name ? name : "(null)");
    }
    return 0;
}
