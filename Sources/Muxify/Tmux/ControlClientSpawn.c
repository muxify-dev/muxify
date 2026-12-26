#include "ControlClientSpawn.h"

#include <errno.h>
#include <fcntl.h>
#include <signal.h>
#include <string.h>
#include <termios.h>
#include <unistd.h>
#include <util.h>

pid_t muxify_forkpty_exec(const char *path, char *const argv[], char *const envp[], int keep_errors,
                         int *master, int *output) {
    // Raw mode, so the pty passes each command through as it is and never echoes.
    struct termios raw;
    memset(&raw, 0, sizeof raw);
    cfmakeraw(&raw);
    cfsetspeed(&raw, B38400);
    sigset_t none;
    sigemptyset(&none);
    struct sigaction byDefault;
    memset(&byDefault, 0, sizeof byDefault);
    byDefault.sa_handler = SIG_DFL;
    int maxFD = getdtablesize();

    int ends[2];
    if (pipe(ends) != 0) return -1;
    fcntl(ends[0], F_SETFD, FD_CLOEXEC);
    fcntl(ends[1], F_SETFD, FD_CLOEXEC);

    pid_t pid = forkpty(master, NULL, &raw, NULL);
    if (pid == 0) {
        // Only async-signal-safe calls from here on: the parent has threads.
        // A client that inherits an ignored SIGHUP would outlive the hangup.
        for (int sig = 1; sig < NSIG; sig++) sigaction(sig, &byDefault, NULL);
        sigprocmask(SIG_SETMASK, &none, NULL);
        dup2(ends[1], STDOUT_FILENO);
        int devNull = keep_errors ? dup(ends[1]) : open("/dev/null", O_WRONLY);
        if (devNull >= 0) {
            dup2(devNull, STDERR_FILENO);
            if (devNull > STDERR_FILENO) close(devNull);
        }
        for (int fd = STDERR_FILENO + 1; fd < maxFD; fd++) close(fd);
        execve(path, argv, envp);
        _exit(127);
    }
    int error = errno;
    close(ends[1]);
    if (pid > 0) {
        fcntl(*master, F_SETFD, FD_CLOEXEC);
        *output = ends[0];
    } else {
        close(ends[0]);
        errno = error;
    }
    return pid;
}
