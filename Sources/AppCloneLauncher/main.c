// Every clone's main executable. It sets up the clone's environment
// and arguments, then execs the vendor's binary, so the PID and the bundle
// identity (Dock icon) stay the same.
//
// Some apps make themselves the default for their URL scheme on every launch,
// which would send the original's sign-in links to the clone. So this also starts
// a small guard, which is this same binary in a second mode, that hands the
// schemes back. In a third mode it cleans up after `appclone login`.
#include <CoreServices/CoreServices.h>
#include <errno.h>
#include <fcntl.h>
#include <libgen.h>
#include <limits.h>
#include <mach-o/dyld.h>
#include <signal.h>
#include <spawn.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/file.h>
#include <sys/stat.h>
#include <unistd.h>

extern char **environ;

#define GUARD_FLAG "--appclone-scheme-guard"
#define WATCH_FLAG "--appclone-login-watch"
enum { GUARD_SECONDS = 180 };

static void fail(const char *what) {
  fprintf(stderr, "appclone launcher: %s\n", what);
  exit(111);
}

static char *copyCString(CFTypeRef s) {
  if (!s || CFGetTypeID(s) != CFStringGetTypeID()) return NULL;
  CFIndex size = CFStringGetMaximumSizeForEncoding(CFStringGetLength(s), kCFStringEncodingUTF8) + 1;
  char *out = malloc((size_t)size);
  if (out && CFStringGetCString(s, out, size, kCFStringEncodingUTF8)) return out;
  free(out);
  return NULL;
}

#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"  // the replacements are AppKit-only and async
static CFStringRef copyHandler(CFStringRef scheme) { return LSCopyDefaultHandlerForURLScheme(scheme); }
static void setHandler(CFStringRef scheme, CFStringRef id) { LSSetDefaultHandlerForURLScheme(scheme, id); }
#pragma clang diagnostic pop

// `appclone login` holds a lock while the links are meant to go to a clone.
static int loginActive(const char *lock) {
  int fd = open(lock, O_RDONLY | O_CLOEXEC);
  if (fd < 0) return 0;
  int busy = flock(fd, LOCK_SH | LOCK_NB) != 0 && errno == EWOULDBLOCK;
  close(fd);
  return busy;
}

// Gives each scheme the clone holds to its owner, unless a login is going on.
static void giveBack(int argc, char **argv) {
  CFStringRef clone = CFStringCreateWithCString(NULL, argv[2], kCFStringEncodingUTF8);
  for (int i = 4; i + 1 < argc && !loginActive(argv[3]); i += 2) {
    CFStringRef scheme = CFStringCreateWithCString(NULL, argv[i], kCFStringEncodingUTF8);
    CFStringRef owner = CFStringCreateWithCString(NULL, argv[i + 1], kCFStringEncodingUTF8);
    CFStringRef now = copyHandler(scheme);
    if (now && CFStringCompare(now, clone, kCFCompareCaseInsensitive) == kCFCompareEqualTo) setHandler(scheme, owner);
    if (now) CFRelease(now);
    CFRelease(scheme);
    CFRelease(owner);
  }
  CFRelease(clone);
}

// Waits for a login to end, however it ends, then gives the links back. Same arguments as
// the guard. It must outlive the login, so Ctrl-C and a closed terminal don't stop it.
static int runLoginWatch(int argc, char **argv) {
  int ignored[] = {SIGINT, SIGQUIT, SIGHUP, SIGTSTP};
  for (int i = 0; i < 4; i++) signal(ignored[i], SIG_IGN);
  while (loginActive(argv[3])) usleep(250000);
  for (int i = 0; i < 4; i++) {  // a change made just before the end can arrive late
    giveBack(argc, argv);
    usleep(500000);
  }
  return 0;
}

// argv: self GUARD_FLAG <clone bundle id> <login lock file> <scheme> <owner bundle id> [<scheme> <owner>]...
static int runGuard(int argc, char **argv) {
  pid_t app = getppid();  // exec kept the launcher's PID
  for (int half = 0; half < GUARD_SECONDS * 2; half++) {
    int appGone = getppid() != app;  // checked first, so there's one last pass after it quits
    giveBack(argc, argv);
    if (appGone) break;
    usleep(500000);
  }
  return 0;
}

static void startGuard(const char *self, CFDictionaryRef config) {
  CFArrayRef schemes = CFDictionaryGetValue(config, CFSTR("urlSchemes"));
  CFStringRef original = CFDictionaryGetValue(config, CFSTR("originalBundleID"));
  CFStringRef clone = CFBundleGetIdentifier(CFBundleGetMainBundle());
  if (!schemes || !original || !clone) return;
  char *lock = copyCString(CFDictionaryGetValue(config, CFSTR("loginLock")));
  char **args = calloc((size_t)(5 + 2 * CFArrayGetCount(schemes)), sizeof *args);
  if (!args) return;
  args[0] = (char *)self;
  args[1] = GUARD_FLAG;
  args[2] = copyCString(clone);
  args[3] = lock ? lock : "";
  int n = 4;
  for (CFIndex i = 0; i < CFArrayGetCount(schemes); i++) {
    CFStringRef scheme = CFArrayGetValueAtIndex(schemes, i);
    CFStringRef owner = copyHandler(scheme);
    // If a clone holds it already, an earlier guard didn't finish: use the original app.
    if (owner && CFStringFind(owner, CFSTR(".appclone."), kCFCompareCaseInsensitive).location != kCFNotFound) {
      CFRelease(owner);
      owner = NULL;
    }
    args[n++] = copyCString(scheme);
    args[n++] = copyCString(owner ? owner : original);
    if (owner) CFRelease(owner);
  }
  if (n == 4) return;
  for (int i = 0; i < n; i++) if (!args[i]) return;

  posix_spawn_file_actions_t files;
  posix_spawnattr_t attrs;
  posix_spawn_file_actions_init(&files);
  for (int fd = 0; fd < 3; fd++) posix_spawn_file_actions_addopen(&files, fd, "/dev/null", O_RDWR, 0);
  posix_spawnattr_init(&attrs);
  posix_spawnattr_setflags(&attrs, POSIX_SPAWN_SETSID | POSIX_SPAWN_CLOEXEC_DEFAULT);
  pid_t pid;
  if (posix_spawn(&pid, self, &files, &attrs, args, environ) != 0) fprintf(stderr, "appclone launcher: can't start the URL scheme guard\n");
}

static void setEnv(const void *key, const void *value, void *unused) {
  char *k = copyCString(key), *v = copyCString(value);
  if (!k || !v || setenv(k, v, 1) != 0) fail("bad env entry in appclone-launch.plist");
  free(k);
  free(v);
}

static CFDictionaryRef readConfig(const char *path) {
  CFURLRef url = CFURLCreateFromFileSystemRepresentation(NULL, (const UInt8 *)path, (CFIndex)strlen(path), false);
  CFReadStreamRef in = CFReadStreamCreateWithFile(NULL, url);
  if (!in || !CFReadStreamOpen(in)) fail("can't open appclone-launch.plist");
  CFPropertyListRef p = CFPropertyListCreateWithStream(NULL, in, 0, kCFPropertyListImmutable, NULL, NULL);
  if (!p || CFGetTypeID(p) != CFDictionaryGetTypeID()) fail("can't read appclone-launch.plist");
  return p;
}

// Puts back the short link to the profile if it was deleted. Without it, the app would
// make a real folder there and keep its data outside the profile.
static void restoreShortLink(CFDictionaryRef config) {
  char *link = copyCString(CFDictionaryGetValue(config, CFSTR("shortLink")));
  char *profile = copyCString(CFDictionaryGetValue(config, CFSTR("profile")));
  struct stat st;
  if (!link || !profile || lstat(link, &st) == 0) return;
  char dir[PATH_MAX];
  strlcpy(dir, link, sizeof dir);
  mkdir(dirname(dir), 0755);
  if (symlink(profile, link) != 0) perror(link);
}

int main(int argc, char **argv) {
  if (argc >= 6 && !strcmp(argv[1], GUARD_FLAG)) return runGuard(argc, argv);
  if (argc >= 6 && !strcmp(argv[1], WATCH_FLAG)) return runLoginWatch(argc, argv);

  char raw[PATH_MAX], self[PATH_MAX], copy[PATH_MAX], path[PATH_MAX];
  uint32_t size = sizeof raw;
  if (_NSGetExecutablePath(raw, &size) != 0 || !realpath(raw, self)) fail("can't find my own path");
  strlcpy(copy, self, sizeof copy);
  const char *dir = dirname(copy);
  snprintf(path, sizeof path, "%s/../Resources/appclone-launch.plist", dir);
  CFDictionaryRef config = readConfig(path);

  char *executable = copyCString(CFDictionaryGetValue(config, CFSTR("realExecutable")));
  if (!executable) fail("no realExecutable in appclone-launch.plist");
  static char real[PATH_MAX];
  snprintf(real, sizeof real, "%s/%s", dir, executable);

  // The `code` and `cursor` commands run the app's executable as plain Node, which
  // refuses options it doesn't know. Nothing is launched then, so no guard either.
  // Apps built without that ability ignore the variable and start normally.
  const char *node = getenv("ELECTRON_RUN_AS_NODE");
  int asNode = node && *node && CFDictionaryGetValue(config, CFSTR("runsAsNode")) == kCFBooleanTrue;

  restoreShortLink(config);

  if (!asNode) startGuard(self, config);  // before the environment changes, so it sees the real home

  CFDictionaryRef env = CFDictionaryGetValue(config, CFSTR("env"));
  if (env) CFDictionaryApplyFunction(env, setEnv, NULL);

  CFArrayRef extra = asNode ? NULL : CFDictionaryGetValue(config, CFSTR("args"));
  CFIndex extras = extra ? CFArrayGetCount(extra) : 0;
  char **args = calloc((size_t)(argc + extras + 1), sizeof *args);
  if (!args) fail("out of memory");
  int n = 0;
  args[n++] = real;
  for (CFIndex i = 0; i < extras; i++) {
    if (!(args[n++] = copyCString(CFArrayGetValueAtIndex(extra, i)))) fail("bad args entry in appclone-launch.plist");
  }
  for (int i = 1; i < argc; i++) args[n++] = argv[i];  // deep links and files passed by macOS
  execv(real, args);
  perror(real);
  return 112;
}
