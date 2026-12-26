#ifndef MUXIFY_CONTROL_CLIENT_SPAWN_H
#define MUXIFY_CONTROL_CLIENT_SPAWN_H

#include <sys/types.h>

/// Runs `path` in a new session whose controlling terminal is a raw pty, with
/// stdin on the pty, stdout on a pipe and stderr on /dev/null, or on that pipe
/// with `keep_errors`. Returns the child's pid and stores the pty master and the pipe's read end, both
/// close-on-exec, in `*master` and `*output`; returns -1 with errno set on
/// failure.
pid_t muxify_forkpty_exec(const char *path, char *const argv[], char *const envp[], int keep_errors,
                         int *master, int *output);

#endif
