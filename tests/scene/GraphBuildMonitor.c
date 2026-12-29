// Avoid spawning ps, grep and sleep in the middle of frame measurements.
// Compile separately from the profiled app. Read only process names and status.
#include <errno.h>
#include <spawn.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/sysctl.h>
#include <sys/wait.h>
#include <unistd.h>

extern char **environ;

static int building(void) {
  static const char *const tools[] = {
    "swift-frontend", "swiftc", "swift-driver", "cargo", "rustc", "xcodebuild",
    "clang", "clang++", "ld", "zig", "ninja", "make"
  };
  static struct kinfo_proc *list;
  static size_t capacity;
  int mib[] = {CTL_KERN, KERN_PROC, KERN_PROC_ALL, 0};
  size_t bytes = capacity;
  while (!list || sysctl(mib, 4, list, &bytes, NULL, 0) != 0) {
    if (list && errno != ENOMEM) { perror("sysctl"); exit(6); }
    if (sysctl(mib, 4, NULL, &bytes, NULL, 0)) { perror("sysctl"); exit(6); }
    capacity = bytes + 128 * sizeof(*list);
    list = realloc(list, capacity);
    if (!list) exit(6);
    bytes = capacity;
  }
  for (size_t i = 0; i < bytes / sizeof(*list); i++) {
    if (list[i].kp_proc.p_stat == SZOMB) continue;
    for (size_t j = 0; j < sizeof(tools) / sizeof(*tools); j++)
      if (!strcmp(list[i].kp_proc.p_comm, tools[j])) return 1;
  }
  return 0;
}

int main(int argc, char **argv) {
  if (argc != 2) return 2;
  for (int quiet = 0; quiet < 50;) {
    usleep(100000);
    quiet = building() ? 0 : quiet + 1;
  }
  pid_t pid;
  int error = posix_spawn(&pid, argv[1], NULL, NULL, argv + 1, environ);
  if (error) { fprintf(stderr, "%s\n", strerror(error)); return 6; }
  int status, overlap = 0;
  for (;;) {
    pid_t result = waitpid(pid, &status, WNOHANG);
    if (result == pid) break;
    if (result < 0 && errno != EINTR) { perror("waitpid"); return 6; }
    overlap |= building();
    usleep(100000);
  }
  if (!WIFEXITED(status)) return 6;
  if (WEXITSTATUS(status)) return WEXITSTATUS(status);
  if (overlap) { fprintf(stderr, "Competing build detected\n"); return 5; }
  return 0;
}
