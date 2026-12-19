/*
 * timeout - run a command with a time limit.
 *
 * GNU coreutils' timeout is not available on this host, and it cannot be a Docker
 * wrapper because the child it must kill is a native Mach-O binary that has to run
 * on the host (src/cpmtest/Makefile: `timeout -s KILL -k 1 5 <emu> ./cmd`).
 *
 * Supported spellings (the subset the build actually uses, plus common aliases):
 *   timeout [-s SIG] [-k SECS] DURATION PROG [ARGS...]
 *   timeout --signal=SIG --kill-after=SECS DURATION PROG [ARGS...]
 * DURATION accepts a plain number or one of the GNU suffixes s/m/h/d.
 *
 * Exit codes follow GNU coreutils: 124 when the deadline fired, 137 when the grace
 * period was needed, 125 on a usage error, 126/127 when the command cannot run,
 * otherwise the child's own status.
 *
 * Build: cc -O2 -Wall -o ~/gnu/bin/timeout timeout.c
 */

#include <errno.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/wait.h>
#include <time.h>
#include <unistd.h>

static pid_t child = -1;
static int term_sig = SIGTERM;

static void forward(int sig)
{
    if (child > 0)
        kill(-child, sig);
    _exit(128 + sig);
}

static int sig_from_name(const char *s)
{
    static const struct { const char *name; int sig; } table[] = {
        { "HUP", SIGHUP },    { "INT", SIGINT },   { "QUIT", SIGQUIT },
        { "KILL", SIGKILL },  { "TERM", SIGTERM }, { "USR1", SIGUSR1 },
        { "USR2", SIGUSR2 },  { "PIPE", SIGPIPE }, { "ALRM", SIGALRM },
    };
    size_t i;
    char *end = NULL;
    long n;

    for (i = 0; i < sizeof(table) / sizeof(table[0]); i++)
        if (strcasecmp(s, table[i].name) == 0)
            return table[i].sig;
    n = strtol(s, &end, 10);
    if (end != s && *end == '\0' && n > 0 && n < 64)
        return (int)n;
    return -1;
}

static double parse_duration(const char *s)
{
    char *end = NULL;
    double v = strtod(s, &end);
    if (end == s || v < 0.0)
        return -1.0;
    while (*end == ' ')
        end++;
    switch (*end) {
    case '\0':
    case 's':
    case 'S':
        break;
    case 'm':
    case 'M':
        v *= 60.0;
        break;
    case 'h':
    case 'H':
        v *= 3600.0;
        break;
    case 'd':
    case 'D':
        v *= 86400.0;
        break;
    default:
        return -1.0;
    }
    return v;
}

static double now_seconds(void)
{
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return (double)ts.tv_sec + (double)ts.tv_nsec / 1e9;
}

static void usage(void)
{
    fprintf(stderr, "timeout: usage: timeout [-s SIG] [-k SECS] DURATION PROG [ARGS...]\n");
    exit(125);
}

int main(int argc, char **argv)
{
    int i = 1;
    double secs, kill_secs = 0.0;
    double start, term_at, kill_at;
    struct sigaction sa;
    int status = 0;
    int timed_out = 0, needed_kill = 0;

    while (i < argc && argv[i][0] == '-' && argv[i][1] != '\0') {
        const char *a = argv[i];
        if (strcmp(a, "--") == 0) {
            i++;
            break;
        } else if (strcmp(a, "-s") == 0 || strcmp(a, "--signal") == 0) {
            if (++i >= argc)
                usage();
            term_sig = sig_from_name(argv[i]);
            if (term_sig < 0)
                usage();
        } else if (strncmp(a, "--signal=", 9) == 0) {
            term_sig = sig_from_name(a + 9);
            if (term_sig < 0)
                usage();
        } else if (strcmp(a, "-k") == 0 || strcmp(a, "--kill-after") == 0) {
            if (++i >= argc)
                usage();
            kill_secs = parse_duration(argv[i]);
            if (kill_secs < 0.0)
                usage();
        } else if (strncmp(a, "--kill-after=", 13) == 0) {
            kill_secs = parse_duration(a + 13);
            if (kill_secs < 0.0)
                usage();
        } else if (strcmp(a, "-v") == 0 || strcmp(a, "--verbose") == 0 ||
                   strcmp(a, "--foreground") == 0 || strcmp(a, "--preserve-status") == 0) {
            ; /* accepted and ignored */
        } else {
            usage();
        }
        i++;
    }

    if (i >= argc)
        usage();
    secs = parse_duration(argv[i]);
    if (secs < 0.0)
        usage();
    i++;
    if (i >= argc)
        usage();

    child = fork();
    if (child < 0) {
        perror("timeout: fork");
        return 126;
    }
    if (child == 0) {
        setpgid(0, 0);
        execvp(argv[i], &argv[i]);
        _exit(errno == ENOENT ? 127 : 126);
    }
    setpgid(child, child);

    memset(&sa, 0, sizeof(sa));
    sa.sa_handler = forward;
    sigaction(SIGINT, &sa, NULL);
    sigaction(SIGTERM, &sa, NULL);
    sigaction(SIGHUP, &sa, NULL);

    start = now_seconds();
    term_at = start + secs;
    kill_at = kill_secs > 0.0 ? term_at + kill_secs : 0.0;

    for (;;) {
        pid_t r = waitpid(child, &status, WNOHANG);
        double now;
        if (r == child)
            break;
        if (r < 0 && errno != EINTR) {
            perror("timeout: waitpid");
            kill(-child, SIGKILL);
            return 126;
        }
        usleep(20 * 1000);
        now = now_seconds();
        if (!timed_out && now >= term_at) {
            timed_out = 1;
            kill(-child, term_sig);
        }
        if (timed_out && kill_at && !needed_kill && now >= kill_at) {
            needed_kill = 1;
            kill(-child, SIGKILL);
        }
        if (timed_out && !kill_at && now > term_at + 10.0) {
            /* No grace period requested, but never hang on an unkillable child. */
            kill(-child, SIGKILL);
        }
    }

    if (timed_out)
        return needed_kill ? 137 : 124;
    if (WIFSIGNALED(status))
        return 128 + WTERMSIG(status);
    return WEXITSTATUS(status);
}
