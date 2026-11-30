// Muxify Session Helper (ADR 0108). Muxify and `muxify` run each local tmux command through this program:
//
//     Muxify Session <socket> <tmux> <server options...> -- <command...>
//
// macOS gives a program in a Pane the Local Network grant of the app that owns the tmux server, and only while that
// app's process runs. A server that Muxify started lost its owner each time Muxify quit. So a command that starts a
// server (new-session, start-server, or no command) first starts it, when none runs on <socket>, as
// `tmux <server options> -D` under a second copy of this program: an app of its own that runs exactly as long as the
// server. Then, and for every other command, this program replaces itself with `tmux <server options> <command...>`.
#include <dlfcn.h>
#include <errno.h>
#include <fcntl.h>
#include <limits.h>
#include <mach-o/dyld.h>
#include <signal.h>
#include <spawn.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/file.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/un.h>
#include <sys/wait.h>
#include <time.h>
#include <unistd.h>

extern char **environ;

static void pause_ms(long ms) {
    struct timespec time = { ms / 1000, (ms % 1000) * 1000000 };
    nanosleep(&time, NULL);
}

// Whether a server accepts connections on the socket.
static int serving(const char *socket_path) {
    struct sockaddr_un address = { .sun_family = AF_UNIX };
    if (strlcpy(address.sun_path, socket_path, sizeof address.sun_path) >= sizeof address.sun_path) return 0;
    int fd = socket(AF_UNIX, SOCK_STREAM, 0);
    if (fd < 0) return 0;
    int connected = connect(fd, (struct sockaddr *)&address, sizeof address) == 0;
    close(fd);
    return connected;
}

// Whether tmux would start a server for the command: tmux's own flags, then commands split by `;`.
static int starts_server(char **command, int count) {
    int i = 0;
    while (i < count && command[i][0] == '-') {
        if (strlen(command[i]) == 2 && strchr("cfLST", command[i][1])) i++;
        i++;
    }
    if (i >= count) return 1;
    for (int first = 1; i < count; i++) {
        const char *word = command[i];
        if (first && (!strcmp(word, "new-session") || !strcmp(word, "new") || !strcmp(word, "start-server") ||
                      !strcmp(word, "start"))) return 1;
        size_t length = strlen(word);
        first = length > 0 && word[length - 1] == ';' && (length < 2 || word[length - 2] != '\\');
    }
    return 0;
}

// `tmux <options> <words...>`, NULL-terminated.
static char **tmux_line(const char *tmux, char **options, int option_count, char **words, int word_count) {
    char **line = calloc(option_count + word_count + 2, sizeof *line);
    line[0] = (char *)tmux;
    memcpy(line + 1, options, option_count * sizeof *line);
    memcpy(line + 1 + option_count, words, word_count * sizeof *line);
    return line;
}

static int run(const char *tmux, char **line) {
    pid_t pid;
    int status;
    if (posix_spawn(&pid, tmux, NULL, NULL, line, environ) != 0) return -1;
    while (waitpid(pid, &status, 0) < 0 && errno == EINTR) {}
    return WIFEXITED(status) ? WEXITSTATUS(status) : -1;
}

// The owner: runs the server in the foreground and waits for it. `-D` turns exit-empty off, so once the first
// Session exists this turns it on again, and the server still ends with its last Session.
static int serve(char **argv, int argc) {
    const char *tmux = argv[1];
    char **options = argv + 2;
    int option_count = argc - 2;
    char *foreground[] = { "-D" };
    pid_t server;
    if (posix_spawn(&server, tmux, NULL, NULL, tmux_line(tmux, options, option_count, foreground, 1), environ) != 0) return 127;
    char *has_session_words[] = { "has-session" };
    char *exit_empty_words[] = { "set-option", "-s", "exit-empty", "on" };
    char **has_session = tmux_line(tmux, options, option_count, has_session_words, 1);
    char **exit_empty = tmux_line(tmux, options, option_count, exit_empty_words, 4);
    int status;
    for (int tries = 0; tries < 200; tries++) {
        if (waitpid(server, &status, WNOHANG) == server) return WIFEXITED(status) ? WEXITSTATUS(status) : 1;
        if (run(tmux, has_session) == 0) {
            run(tmux, exit_empty);
            break;
        }
        pause_ms(50);
    }
    while (waitpid(server, &status, 0) < 0 && errno == EINTR) {}
    return WIFEXITED(status) ? WEXITSTATUS(status) : 1;
}

// Starts the owner, its own responsible process in its own session, and waits until its server accepts connections.
// A lock beside the socket keeps two commands from starting two servers. On any failure the command goes on, and
// tmux starts the server itself, as without this program.
static void start_server(const char *socket_path, const char *tmux, char **options, int option_count) {
    char folder[PATH_MAX], lock_path[PATH_MAX], self[PATH_MAX];
    uint32_t self_size = sizeof self;
    strlcpy(folder, socket_path, sizeof folder);
    char *slash = strrchr(folder, '/');
    if (slash && slash != folder) {
        *slash = '\0';
        mkdir(folder, S_IRWXU); // As tmux makes its socket folder: only the user may enter it.
    }
    snprintf(lock_path, sizeof lock_path, "%s.muxify-start", socket_path);
    int lock = open(lock_path, O_RDWR | O_CREAT | O_CLOEXEC, 0600);
    if (lock < 0) return;
    if (flock(lock, LOCK_EX) == 0 && !serving(socket_path) && _NSGetExecutablePath(self, &self_size) == 0) {
        char **line = calloc(option_count + 5, sizeof *line);
        line[0] = self;
        line[1] = "--serve";
        line[2] = (char *)socket_path;
        line[3] = (char *)tmux;
        memcpy(line + 4, options, option_count * sizeof *line);

        posix_spawnattr_t attributes;
        posix_spawnattr_init(&attributes);
        sigset_t none, all;
        sigemptyset(&none);
        sigfillset(&all);
        posix_spawnattr_setsigmask(&attributes, &none);
        posix_spawnattr_setsigdefault(&attributes, &all);
        posix_spawnattr_setflags(&attributes, POSIX_SPAWN_SETSIGMASK | POSIX_SPAWN_SETSIGDEF | POSIX_SPAWN_SETSID |
                                              POSIX_SPAWN_CLOEXEC_DEFAULT);
        // Private, as iTerm2, Chromium and LLDB use it. Without it the owner counts as whoever ran this command.
        int (*disclaim)(posix_spawnattr_t *, int) = dlsym(RTLD_DEFAULT, "responsibility_spawnattrs_setdisclaim");
        if (disclaim) disclaim(&attributes, 1);
        posix_spawn_file_actions_t actions;
        posix_spawn_file_actions_init(&actions);
        posix_spawn_file_actions_addopen(&actions, 0, "/dev/null", O_RDONLY, 0);
        posix_spawn_file_actions_addopen(&actions, 1, "/dev/null", O_WRONLY, 0);
        posix_spawn_file_actions_addopen(&actions, 2, "/dev/null", O_WRONLY, 0);

        pid_t owner;
        if (posix_spawn(&owner, self, &actions, &attributes, line, environ) == 0) {
            int status;
            for (int tries = 0; tries < 1000 && !serving(socket_path); tries++) {
                if (waitpid(owner, &status, WNOHANG) == owner) break;
                pause_ms(10);
            }
        }
        posix_spawn_file_actions_destroy(&actions);
        posix_spawnattr_destroy(&attributes);
        free(line);
    }
    close(lock);
}

int main(int argc, char **argv) {
    if (argc >= 3 && !strcmp(argv[1], "--serve")) return serve(argv + 2, argc - 2);
    int separator = 0;
    for (int i = 3; i < argc && !separator; i++) if (!strcmp(argv[i], "--")) separator = i;
    if (!separator) {
        fprintf(stderr, "usage: %s <socket> <tmux> <server options...> -- <command...>\n", argv[0]);
        return 64;
    }
    const char *socket_path = argv[1], *tmux = argv[2];
    char **options = argv + 3, **command = argv + separator + 1;
    int option_count = separator - 3, command_count = argc - separator - 1;
    if (starts_server(command, command_count) && !serving(socket_path))
        start_server(socket_path, tmux, options, option_count);
    execv(tmux, tmux_line(tmux, options, option_count, command, command_count));
    fprintf(stderr, "Muxify Session Helper: %s: %s\n", tmux, strerror(errno));
    return 127;
}
