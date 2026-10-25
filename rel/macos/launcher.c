/*
 * Main executable of "Shelly Home.app".
 *
 * Starts the bundled server (the Burrito binary next to this file) as a child
 * and stays alive while it runs. That matters on macOS: the "Local Network"
 * permission belongs to the responsible code, which is this executable, and
 * macOS identifies it by its code signature and Mach-O UUID. A shell script
 * has no UUID of its own, and a launcher that exec()s into a binary that
 * changes with every build loses that identity.
 *
 * Quit signals (Activity Monitor, logout) are forwarded to the whole server
 * process group; if this process is killed outright, the server notices
 * through SHELLY_HOME_LAUNCHER_PID and stops by itself.
 *
 * Built by rel/macos/build.sh. Keep it free of build-specific data so the
 * binary, and with it its UUID, stays the same from build to build.
 */
#include <errno.h>
#include <libgen.h>
#include <limits.h>
#include <mach-o/dyld.h>
#include <signal.h>
#include <spawn.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/wait.h>
#include <unistd.h>

extern char **environ;
static volatile pid_t server = 0;

static void forward(int sig) {
  (void)sig;
  if (server > 0) {
    kill(-server, SIGTERM); /* the Burrito wrapper and the Erlang VM */
  } else {
    _exit(128 + SIGTERM);
  }
}

int main(void) {
  char self[PATH_MAX], real[PATH_MAX], binary[PATH_MAX], pid[32];
  uint32_t size = sizeof(self);

  if (_NSGetExecutablePath(self, &size) != 0 || realpath(self, real) == NULL) {
    perror("shelly-home: cannot locate the app bundle");
    return 1;
  }
  snprintf(binary, sizeof(binary), "%s/shelly_home", dirname(real));
  snprintf(pid, sizeof(pid), "%d", getpid());

  setenv("SHELLY_HOME_APP", "1", 1);
  setenv("SHELLY_HOME_LAUNCHER_PID", pid, 1);

  struct sigaction sa;
  memset(&sa, 0, sizeof(sa));
  sa.sa_handler = forward;
  sigemptyset(&sa.sa_mask);
  sigaction(SIGTERM, &sa, NULL);
  sigaction(SIGINT, &sa, NULL);
  sigaction(SIGHUP, &sa, NULL);

  /* own process group, so one signal reaches the wrapper and the VM */
  posix_spawnattr_t attr;
  posix_spawnattr_init(&attr);
  posix_spawnattr_setflags(&attr, POSIX_SPAWN_SETPGROUP);
  posix_spawnattr_setpgroup(&attr, 0);

  /* --no-halt: Burrito boots through Elixir's CLI, which would otherwise
     stop the VM right after startup */
  char *argv[] = {binary, "--no-halt", NULL};
  pid_t child;
  int err = posix_spawn(&child, binary, NULL, &attr, argv, environ);
  posix_spawnattr_destroy(&attr);
  if (err != 0) {
    fprintf(stderr, "shelly-home: cannot start %s: %s\n", binary, strerror(err));
    return 1;
  }
  server = child;

  int status;
  while (waitpid(child, &status, 0) < 0) {
    if (errno != EINTR) return 1;
  }
  return WIFEXITED(status) ? WEXITSTATUS(status) : 1;
}
