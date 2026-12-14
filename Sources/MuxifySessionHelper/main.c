// Muxify Session Helper (ADR 0108). Muxify and `muxify` run each local tmux command through this program:
//
//     Muxify Session <socket> <tmux> <server options...> -- <command...>
//
// macOS gives a program in a Pane the Local Network grant of the app that owns the tmux server, and only while that
// app's process runs. A server that Muxify started lost its owner each time Muxify quit. So a command that starts a
// server (new-session, start-server, or no command) first starts it, when none runs on <socket>, as
// `tmux <server options> -D` under a second copy of this program: an app of its own that runs exactly as long as the
// server. Then, and for every other command, this program replaces itself with `tmux <server options> <command...>`.
//
// macOS checks the permissions ("grants") of a program in a Pane against this app, not against Muxify. So the app also
// reports and asks for them: `--check` prints one line `<grant> allowed|missing` per grant, and `--request accessibility`
// shows the system prompt. Each runs in a disclaimed copy of this program, as the server does; without that, macOS would
// answer for the app that ran this command.
//
// Every command starts the server's owner through LaunchServices, so the owner, the server and every Pane are in the
// GUI login and can read the login keychain, also when the command came over SSH.
//
// macOS reads a permission of a program in a Pane from the executable file of its responsible process, the owner. An
// update deletes the old Muxify.app, and with it the file of every owner that runs, so their Panes lost Full Disk Access
// until `tmux kill-server`. So the owner and the probe run from a copy of this app that no update deletes, one per
// signature, under ~/Library/Application Support/Muxify/Session Helper/<cdhash>.
#include <ApplicationServices/ApplicationServices.h>
#include <Security/Security.h>
#include <copyfile.h>
#include <dirent.h>
#include <libproc.h>
#include <removefile.h>
#include <dlfcn.h>
#include <dns_sd.h>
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

static int local_network_denied(long milliseconds);
static int wait_for(pid_t pid);

// The owner: runs the server in the foreground and waits for it. `-D` turns exit-empty off, so once the first
// Session exists this turns it on again, and the server still ends with its last Session.
static int serve(char **argv, int argc) {
    // The server can run for days: it must not keep a folder that the user deletes or a volume that the user ejects.
    // LaunchServices starts the owner in `/` too.
    chdir("/");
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
            // With the first Session the server is in use, so macOS asks for Local Network now and not when a program
            // first fails to reach the network. The server is its own process and runs on meanwhile.
            local_network_denied(3000);
            break;
        }
        pause_ms(50);
    }
    while (waitpid(server, &status, 0) < 0 && errno == EINTR) {}
    return WIFEXITED(status) ? WEXITSTATUS(status) : 1;
}

// Attributes for a copy of this program that macOS treats as an app of its own: its own session, default signals, and
// its own responsible process. The disclaim call is private, as iTerm2, Chromium and LLDB use it. Without it the copy
// counts as whoever ran this command.
static void disclaimed_attributes(posix_spawnattr_t *attributes) {
    posix_spawnattr_init(attributes);
    sigset_t none, all;
    sigemptyset(&none);
    sigfillset(&all);
    posix_spawnattr_setsigmask(attributes, &none);
    posix_spawnattr_setsigdefault(attributes, &all);
    posix_spawnattr_setflags(attributes, POSIX_SPAWN_SETSIGMASK | POSIX_SPAWN_SETSIGDEF | POSIX_SPAWN_SETSID |
                                         POSIX_SPAWN_CLOEXEC_DEFAULT);
    int (*disclaim)(posix_spawnattr_t *, int) = dlsym(RTLD_DEFAULT, "responsibility_spawnattrs_setdisclaim");
    if (disclaim) disclaim(attributes, 1);
}

// The folder of the copies: ~/Library/Application Support/Muxify/Session Helper.
static int copies_folder(char *folder, size_t size) {
    const char *home = getenv("HOME");
    if (!home || !*home) return 0;
    return (size_t)snprintf(folder, size, "%s/Library/Application Support/Muxify/Session Helper", home) < size;
}

// The cdhash of the signed bundle at `bundle`, in hex.
static int cdhash(const char *bundle, char *hex, size_t size) {
    CFURLRef url = CFURLCreateFromFileSystemRepresentation(NULL, (const UInt8 *)bundle, strlen(bundle), true);
    SecStaticCodeRef code = NULL;
    CFDictionaryRef information = NULL;
    int found = 0;
    if (url && SecStaticCodeCreateWithPath(url, kSecCSDefaultFlags, &code) == errSecSuccess &&
        SecCodeCopySigningInformation(code, kSecCSDefaultFlags, &information) == errSecSuccess) {
        CFDataRef unique = CFDictionaryGetValue(information, kSecCodeInfoUnique);
        if (unique && (size_t)CFDataGetLength(unique) * 2 < size) {
            const UInt8 *bytes = CFDataGetBytePtr(unique);
            for (CFIndex i = 0; i < CFDataGetLength(unique); i++) snprintf(hex + i * 2, 3, "%02x", bytes[i]);
            found = CFDataGetLength(unique) > 0;
        }
    }
    if (information) CFRelease(information);
    if (code) CFRelease(code);
    if (url) CFRelease(url);
    return found;
}

// Whether a process runs an executable inside `folder`.
static int in_use(const char *folder) {
    int count = proc_listallpids(NULL, 0);
    if (count <= 0) return 1;
    pid_t *pids = calloc(count + 64, sizeof *pids);
    count = proc_listallpids(pids, (count + 64) * sizeof *pids);
    size_t length = strlen(folder);
    int used = count <= 0;
    char path[PROC_PIDPATHINFO_MAXSIZE];
    for (int i = 0; i < count && !used; i++)
        used = proc_pidpath(pids[i], path, sizeof path) > 0 && !strncmp(path, folder, length) && path[length] == '/';
    free(pids);
    return used;
}

// Removes each copy but `keep` that no process runs. A copy younger than a minute stays: a command that has just made
// it may not have started its owner yet. LaunchServices registered each copy that ran, and System Settings lists each
// copy it knows (ADR 0115), so a removed copy is unregistered first.
static void remove_unused_copies(const char *folder, const char *keep, const char *name) {
    static char lsregister[] = "/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework"
                               "/Support/lsregister";
    DIR *directory = opendir(folder);
    if (!directory) return;
    struct dirent *entry;
    char path[PATH_MAX];
    struct stat info;
    while ((entry = readdir(directory))) {
        if (entry->d_name[0] == '.' || !strcmp(entry->d_name, keep)) continue;
        snprintf(path, sizeof path, "%s/%s", folder, entry->d_name);
        if (stat(path, &info) != 0 || time(NULL) - info.st_mtime < 60 || in_use(path)) continue;
        char bundle[PATH_MAX];
        snprintf(bundle, sizeof bundle, "%s/%s", path, name);
        char *unregister[] = { lsregister, "-u", bundle, NULL };
        // Its output must not reach the caller, which reads the tmux command's output.
        posix_spawn_file_actions_t quiet;
        posix_spawn_file_actions_init(&quiet);
        posix_spawn_file_actions_addopen(&quiet, 1, "/dev/null", O_WRONLY, 0);
        posix_spawn_file_actions_addopen(&quiet, 2, "/dev/null", O_WRONLY, 0);
        pid_t pid;
        if (posix_spawn(&pid, lsregister, &quiet, NULL, unregister, environ) == 0) wait_for(pid);
        posix_spawn_file_actions_destroy(&quiet);
        removefile(path, NULL, REMOVEFILE_RECURSIVE);
    }
    closedir(directory);
}

// The executable that the owner and the probe run: this program in its copy, made when there is none. This program
// itself when it is a copy, and when no copy can be made.
static void runner(char *executable, size_t size) {
    char self[PATH_MAX], real[PATH_MAX], folder[PATH_MAX], bundle[PATH_MAX], hex[128], copy[PATH_MAX], partial[PATH_MAX];
    uint32_t self_size = sizeof self;
    if (_NSGetExecutablePath(self, &self_size) != 0 || !realpath(self, real)) {
        strlcpy(executable, self, size);
        return;
    }
    strlcpy(executable, real, size);
    // <bundle>/Contents/MacOS/<executable>
    strlcpy(bundle, real, sizeof bundle);
    for (int i = 0; i < 3; i++) {
        char *slash = strrchr(bundle, '/');
        if (!slash) return;
        *slash = '\0';
    }
    // The real path, as the kernel names a running executable: /private/tmp for /tmp.
    char wanted[PATH_MAX];
    if (!copies_folder(wanted, sizeof wanted)) return;
    mkpath_np(wanted, S_IRWXU); // An error, also EEXIST, leaves the folder to realpath.
    if (!realpath(wanted, folder)) return;
    size_t folder_length = strlen(folder);
    if (!strncmp(real, folder, folder_length) && real[folder_length] == '/') return;
    if (!cdhash(bundle, hex, sizeof hex)) return;
    const char *name = strrchr(bundle, '/') + 1, *program = strrchr(real, '/') + 1;
    snprintf(copy, sizeof copy, "%s/%s/%s", folder, hex, name);
    char copied[PATH_MAX];
    snprintf(copied, sizeof copied, "%s/Contents/MacOS/%s", copy, program);
    if (access(copied, X_OK) != 0) {
        snprintf(partial, sizeof partial, "%s/%s.%d", folder, hex, getpid());
        mkpath_np(partial, S_IRWXU);
        char partial_bundle[PATH_MAX], whole[PATH_MAX];
        snprintf(partial_bundle, sizeof partial_bundle, "%s/%s", partial, name);
        snprintf(whole, sizeof whole, "%s/%s", folder, hex);
        // The whole copy appears at once, so no command runs a half-made one. When another command made it first,
        // the rename fails and that copy stays.
        if (copyfile(bundle, partial_bundle, NULL, COPYFILE_ALL | COPYFILE_RECURSIVE) != 0 || rename(partial, whole) != 0)
            removefile(partial, NULL, REMOVEFILE_RECURSIVE);
        if (access(copied, X_OK) != 0) return;
    }
    remove_unused_copies(folder, hex, name);
    strlcpy(executable, copied, size);
}

// The grants. Each probe answers what macOS says for this process.

static void on_browse(DNSServiceRef ref, DNSServiceFlags flags, uint32_t interface, DNSServiceErrorType error,
                      const char *name, const char *type, const char *domain, void *context) {
    if (error == kDNSServiceErr_PolicyDenied) *(int *)context = 1;
}

// Browses for `_ssh._tcp` for `milliseconds` and answers whether Local Network is denied. The first browse of an app
// that macOS has not asked yet shows its prompt.
static int local_network_denied(long milliseconds) {
    DNSServiceRef browse;
    int denied = 0;
    if (DNSServiceBrowse(&browse, 0, 0, "_ssh._tcp", "local", on_browse, &denied) != kDNSServiceErr_NoError) return 0;
    int fd = DNSServiceRefSockFD(browse);
    struct timespec started, now;
    clock_gettime(CLOCK_MONOTONIC, &started);
    for (;;) {
        clock_gettime(CLOCK_MONOTONIC, &now);
        long left = milliseconds - ((now.tv_sec - started.tv_sec) * 1000 + (now.tv_nsec - started.tv_nsec) / 1000000);
        if (left <= 0) break;
        fd_set readable;
        FD_ZERO(&readable);
        FD_SET(fd, &readable);
        struct timeval wait = { left / 1000, (left % 1000) * 1000 };
        int ready = select(fd + 1, &readable, NULL, NULL, &wait);
        if (ready > 0 && DNSServiceProcessResult(browse) != kDNSServiceErr_NoError) break;
        if (ready < 0 && errno != EINTR) break;
    }
    DNSServiceRefDeallocate(browse);
    return denied;
}

// Full Disk Access is the right to open the TCC database.
static int full_disk_denied(void) {
    const char *home = getenv("HOME");
    char path[PATH_MAX];
    if (!home) return 0;
    snprintf(path, sizeof path, "%s/Library/Application Support/com.apple.TCC/TCC.db", home);
    int fd = open(path, O_RDONLY);
    if (fd >= 0) {
        close(fd);
        return 0;
    }
    return errno == EPERM || errno == EACCES;
}

static int probe(void) {
    printf("local-network %s\n", local_network_denied(1500) ? "missing" : "allowed");
    printf("accessibility %s\n", AXIsProcessTrusted() ? "allowed" : "missing");
    printf("full-disk %s\n", full_disk_denied() ? "missing" : "allowed");
    return 0;
}

// Asks macOS to show its prompt for Accessibility, and stays so the prompt is not lost with a short-lived process.
static int prompt_accessibility(void) {
    const void *keys[] = { kAXTrustedCheckOptionPrompt }, *values[] = { kCFBooleanTrue };
    CFDictionaryRef options = CFDictionaryCreate(NULL, keys, values, 1, &kCFTypeDictionaryKeyCallBacks,
                                                 &kCFTypeDictionaryValueCallBacks);
    AXIsProcessTrustedWithOptions(options);
    CFRelease(options);
    sleep(3);
    return 0;
}

// Starts `<this program> <word> <argument>` as a disclaimed copy, with its standard output on `output` when that is
// not -1, and answers its pid, or -1.
static pid_t spawn_disclaimed(const char *word, const char *argument, int output) {
    char self[PATH_MAX];
    runner(self, sizeof self);
    char *line[] = { self, (char *)word, (char *)argument, NULL };
    posix_spawnattr_t attributes;
    disclaimed_attributes(&attributes);
    posix_spawn_file_actions_t actions;
    posix_spawn_file_actions_init(&actions);
    posix_spawn_file_actions_addopen(&actions, 0, "/dev/null", O_RDONLY, 0);
    if (output >= 0) posix_spawn_file_actions_adddup2(&actions, output, 1);
    else posix_spawn_file_actions_addopen(&actions, 1, "/dev/null", O_WRONLY, 0);
    posix_spawn_file_actions_addopen(&actions, 2, "/dev/null", O_WRONLY, 0);
    pid_t pid;
    if (posix_spawn(&pid, self, &actions, &attributes, line, environ) != 0) pid = -1;
    posix_spawn_file_actions_destroy(&actions);
    posix_spawnattr_destroy(&attributes);
    return pid;
}

static int wait_for(pid_t pid) {
    int status;
    while (waitpid(pid, &status, 0) < 0 && errno == EINTR) {}
    return WIFEXITED(status) ? WEXITSTATUS(status) : 1;
}

// `--check`: the probe's lines, relayed from a disclaimed copy.
static int check(void) {
    int pipes[2];
    if (pipe(pipes) != 0) return 1;
    pid_t probe_pid = spawn_disclaimed("--probe", NULL, pipes[1]);
    close(pipes[1]);
    if (probe_pid < 0) return 1;
    char buffer[512];
    ssize_t count;
    while ((count = read(pipes[0], buffer, sizeof buffer)) > 0 || (count < 0 && errno == EINTR))
        if (count > 0) fwrite(buffer, 1, count, stdout);
    close(pipes[0]);
    fflush(stdout);
    return wait_for(probe_pid);
}

// Starts the owner `line` as a disclaimed copy of this program, and answers its pid, or -1. Only for when LaunchServices
// cannot start it: the owner then stays in the caller's login.
static pid_t spawn_owner(char **line) {
    posix_spawnattr_t attributes;
    disclaimed_attributes(&attributes);
    posix_spawn_file_actions_t actions;
    posix_spawn_file_actions_init(&actions);
    posix_spawn_file_actions_addopen(&actions, 0, "/dev/null", O_RDONLY, 0);
    posix_spawn_file_actions_addopen(&actions, 1, "/dev/null", O_WRONLY, 0);
    posix_spawn_file_actions_addopen(&actions, 2, "/dev/null", O_WRONLY, 0);
    pid_t owner;
    if (posix_spawn(&owner, line[0], &actions, &attributes, line, environ) != 0) owner = -1;
    posix_spawn_file_actions_destroy(&actions);
    posix_spawnattr_destroy(&attributes);
    return owner;
}

// The words after `open` that start a new instance of the app `bundle` in the GUI login, in the background, with
// `arguments` and with each variable of `environment`: LaunchServices gives an app no environment of the caller's.
// NULL-terminated.
static char **open_line(const char *bundle, char **arguments, int argument_count, char **environment) {
    int variable_count = 0;
    while (environment[variable_count]) variable_count++;
    char **line = calloc(7 + 2 * variable_count + 1 + argument_count + 1, sizeof *line);
    int count = 0;
    line[count++] = "/usr/bin/open";
    line[count++] = "-n";
    line[count++] = "-W";
    line[count++] = "-g";
    line[count++] = "-j";
    line[count++] = "-a";
    line[count++] = (char *)bundle;
    for (int i = 0; i < variable_count; i++) {
        if (!strchr(environment[i], '=')) continue;
        line[count++] = "--env";
        line[count++] = environment[i];
    }
    line[count++] = "--args";
    memcpy(line + count, arguments, argument_count * sizeof *line);
    return line;
}

// A process can have a pid long before macOS runs its first instruction. The owner's lock starts
// the socket deadline. Query it without taking it away from a helper that is just starting.
static int owner_running(int fd) {
    struct flock lock = { .l_type = F_WRLCK, .l_whence = SEEK_SET };
    return fcntl(fd, F_GETLK, &lock) == 0 && lock.l_type != F_UNLCK;
}

// Allow up to 45 seconds for macOS to launch each owner, within the caller's 120 second limit.
// Once an owner has the lock, tmux has the same ten seconds to listen as before.
static void wait_for_start(pid_t *child, int fd, const char *socket_path) {
    struct timespec now;
    clock_gettime(CLOCK_MONOTONIC, &now);
    double deadline = now.tv_sec + now.tv_nsec / 1e9 + 45;
    int claimed = 0;
    while (!serving(socket_path)) {
        if (*child > 0) {
            pid_t ended = waitpid(*child, NULL, WNOHANG);
            if (ended == *child || (ended < 0 && errno != EINTR)) *child = -1;
        }
        int running = owner_running(fd);
        if (!running && (claimed || *child < 0)) break;
        clock_gettime(CLOCK_MONOTONIC, &now);
        double current = now.tv_sec + now.tv_nsec / 1e9;
        if (running && !claimed) {
            claimed = 1;
            deadline = current + 10;
        }
        if (current >= deadline) break;
        pause_ms(10);
    }
}

// With -W, open ends if the owner exits early. Once tmux listens, only the launcher has to go.
static int open_owner(char **line, int count, const char *socket_path, int fd) {
    char bundle[PATH_MAX];
    if (!realpath(line[0], bundle)) return 0;
    // <bundle>/Contents/MacOS/<executable>
    for (int i = 0; i < 3; i++) {
        char *slash = strrchr(bundle, '/');
        if (!slash) return 0;
        *slash = '\0';
    }
    size_t length = strlen(bundle);
    if (length < 4 || strcmp(bundle + length - 4, ".app")) return 0;
    char **open_words = open_line(bundle, line + 1, count - 1, environ);
    posix_spawn_file_actions_t actions;
    posix_spawn_file_actions_init(&actions);
    posix_spawn_file_actions_addopen(&actions, 0, "/dev/null", O_RDONLY, 0);
    posix_spawn_file_actions_addopen(&actions, 1, "/dev/null", O_WRONLY, 0);
    posix_spawn_file_actions_addopen(&actions, 2, "/dev/null", O_WRONLY, 0);
    pid_t opener;
    if (posix_spawn(&opener, open_words[0], &actions, NULL, open_words, environ) != 0) opener = -1;
    posix_spawn_file_actions_destroy(&actions);
    free(open_words);
    if (opener < 0) return 0;
    wait_for_start(&opener, fd, socket_path);
    if (opener > 0) {
        kill(opener, SIGKILL);
        wait_for(opener);
    }
    return serving(socket_path);
}

// The GUI owner and its fallback share one start attempt. Only one can run tmux, and a late launch
// cannot claim a start that the command has already finished.
static int claim_and_serve(const char *attempt, char **argv, int argc) {
    int claim = open(attempt, O_RDWR | O_CLOEXEC | O_NOFOLLOW);
    if (claim < 0) return 1;
    struct stat info;
    struct flock lock = { .l_type = F_WRLCK, .l_whence = SEEK_SET };
    if (fcntl(claim, F_SETLK, &lock) || fstat(claim, &info) || !info.st_nlink || serving(argv[0])) {
        close(claim);
        return 1;
    }
    int result = serve(argv, argc);
    close(claim);
    return result;
}

// Starts the owner, its own responsible process in its own session, and waits until its server accepts connections.
// A lock beside the socket keeps two commands from starting two servers. On any failure the command goes on, and
// tmux starts the server itself, as without this program.
static void start_server(const char *socket_path, const char *tmux, char **options, int option_count) {
    char folder[PATH_MAX], lock_path[PATH_MAX], self[PATH_MAX];
    strlcpy(folder, socket_path, sizeof folder);
    char *slash = strrchr(folder, '/');
    if (slash && slash != folder) {
        *slash = '\0';
        mkdir(folder, S_IRWXU); // As tmux makes its socket folder: only the user may enter it.
    }
    snprintf(lock_path, sizeof lock_path, "%s.muxify-start", socket_path);
    int lock = open(lock_path, O_RDWR | O_CREAT | O_CLOEXEC, 0600);
    if (lock < 0) return;
    if (flock(lock, LOCK_EX) == 0 && !serving(socket_path)) {
        runner(self, sizeof self);
        char attempt[PATH_MAX];
        snprintf(attempt, sizeof attempt, "%s.muxify-owner.XXXXXX", socket_path);
        int fd = mkstemp(attempt);
        if (fd < 0) {
            close(lock);
            return;
        }
        fcntl(fd, F_SETFD, FD_CLOEXEC);
        int count = option_count + 5;
        char **line = calloc(count + 1, sizeof *line);
        line[0] = self;
        line[1] = "--serve";
        line[2] = attempt;
        line[3] = (char *)socket_path;
        line[4] = (char *)tmux;
        memcpy(line + 5, options, option_count * sizeof *line);

        if (!open_owner(line, count, socket_path, fd)) {
            fprintf(stderr, "Muxify Session Helper: LaunchServices did not start the server, so its Panes may not read "
                            "the login keychain.\n");
            pid_t owner = spawn_owner(line);
            if (owner > 0) wait_for_start(&owner, fd, socket_path);
        }
        unlink(attempt);
        close(fd);
        free(line);
    }
    close(lock);
}

int main(int argc, char **argv) {
    if (argc == 2 && !strcmp(argv[1], "--check")) return check();
    if (argc == 2 && !strcmp(argv[1], "--probe")) return probe();
    if (argc == 3 && !strcmp(argv[1], "--request") && !strcmp(argv[2], "accessibility")) {
        pid_t prompt = spawn_disclaimed("--prompt", "accessibility", -1);
        return prompt < 0 ? 1 : wait_for(prompt);
    }
    if (argc == 3 && !strcmp(argv[1], "--prompt") && !strcmp(argv[2], "accessibility")) return prompt_accessibility();
    if (argc >= 5 && !strcmp(argv[1], "--serve")) return claim_and_serve(argv[2], argv + 3, argc - 3);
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
