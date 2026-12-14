/* A counting fdatasync and fsync, loaded with LD_PRELOAD on Linux (test/fsync_test.agc). Each call on a regular file or a
   directory appends "<call> <path> <size>\n" to the file FSYNC_SHIM_LOG, so a test sees the order of the syncs against
   the marks that the program under test appends to the same file; then the real call runs. A file that is deleted with
   unlink or unlinkat is logged too, as "unlink <path>", before the real call. FSYNC_SHIM_CRASH kills the process at
   one of these calls (see crash_at): a process crash, not a power loss, since SIGKILL keeps the page cache; the order
   of the syncs is what the earlier tests of fsync_test.agc check. Based on tests/fixtures/fsync_shim.c of the agentica
   repository, which logs regular files only. */
#define _GNU_SOURCE
#include <dlfcn.h>
#include <fcntl.h>
#include <stdio.h>
#include <signal.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>

static void append_line(const char *line, int len) {
  const char *log = getenv("FSYNC_SHIM_LOG");
  if (!log) return;
  int out = open(log, O_WRONLY | O_APPEND | O_CREAT | O_CLOEXEC, 0644);
  if (out < 0) return;
  /* One write per line: O_APPEND keeps lines of two pool threads whole. */
  (void)!write(out, line, (size_t)len);
  close(out);
}

/* FSYNC_SHIM_CRASH="before|after N NEEDLE" kills the process with SIGKILL at the Nth call whose log line contains
   NEEDLE, before or after the real call (it logs "crash" first), so a test sees what a process that dies there
   leaves on the disk. */
static void crash_at(const char *when, const char *line) {
  const char *spec = getenv("FSYNC_SHIM_CRASH");
  char word[16];
  int nth, used = 0;
  static int seen = 0;
  if (!spec || sscanf(spec, "%15s %d %n", word, &nth, &used) != 2 || strcmp(word, when) != 0) return;
  if (!strstr(line, spec + used) || __atomic_add_fetch(&seen, 1, __ATOMIC_SEQ_CST) < nth) return;
  append_line("crash\n", 6);
  kill(getpid(), SIGKILL);
}

/* Logs the sync of fd and leaves the line in `line`; false when fd is not a file or a directory. */
static int note(const char *call, int fd, char *line, size_t cap) {
  struct stat info;
  if (fstat(fd, &info) != 0 || !(S_ISREG(info.st_mode) || S_ISDIR(info.st_mode))) return 0;
  char link[64], path[4096];
  snprintf(link, sizeof link, "/proc/self/fd/%d", fd);
  ssize_t n = readlink(link, path, sizeof path - 1);
  if (n < 0) return 0;
  path[n] = '\0';
  int len = snprintf(line, cap, "%s %s %lld\n", call, path, (long long)info.st_size);
  append_line(line, len);
  return 1;
}

int fdatasync(int fd) {
  char line[4200];
  int logged = note("fdatasync", fd, line, sizeof line);
  if (logged) crash_at("before", line);
  int result = ((int (*)(int))dlsym(RTLD_NEXT, "fdatasync"))(fd);
  if (logged) crash_at("after", line);
  return result;
}

int fsync(int fd) {
  char line[4200];
  int logged = note("fsync", fd, line, sizeof line);
  if (logged) crash_at("before", line);
  int result = ((int (*)(int))dlsym(RTLD_NEXT, "fsync"))(fd);
  if (logged) crash_at("after", line);
  return result;
}

static void note_path(const char *call, const char *path, char *line, size_t cap) {
  line[0] = 0;
  int len = snprintf(line, cap, "%s %s\n", call, path);
  if (len < 0) return;
  if ((size_t)len > cap - 1) len = (int)(cap - 1);
  append_line(line, len);
}

int unlink(const char *path) {
  char line[4200];
  note_path("unlink", path, line, sizeof line);
  crash_at("before", line);
  int result = ((int (*)(const char *))dlsym(RTLD_NEXT, "unlink"))(path);
  crash_at("after", line);
  return result;
}

int unlinkat(int dirfd, const char *path, int flags) {
  char line[4200];
  note_path("unlinkat", path, line, sizeof line);
  crash_at("before", line);
  int result = ((int (*)(int, const char *, int))dlsym(RTLD_NEXT, "unlinkat"))(dirfd, path, flags);
  crash_at("after", line);
  return result;
}
