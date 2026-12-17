// Pretend vendor app for the integration tests.
//   --out=<file>      write argv, HOME and the main bundle's ID there
//   --claim=<scheme>  make this bundle the scheme's default, as Claude does on launch
//   --stay=<seconds>  keep running
#include <CoreServices/CoreServices.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

// Electron's switches, as they appear in its binary. The first one is "may run as Node".
__attribute__((used)) static const char fuses[] = "dL7pKGdnNz796PbbjQWNKmHXBZaB9tsX\x01\x08" "10000000";

int main(int argc, char **argv) {
  const char *out = NULL, *claim = NULL;
  int stay = 0;
  for (int i = 1; i < argc; i++) {
    if (!strncmp(argv[i], "--out=", 6)) out = argv[i] + 6;
    if (!strncmp(argv[i], "--claim=", 8)) claim = argv[i] + 8;
    if (!strncmp(argv[i], "--stay=", 7)) stay = atoi(argv[i] + 7);
  }
  CFStringRef bundleID = CFBundleGetIdentifier(CFBundleGetMainBundle());
  char id[512] = "", claimed[512] = "";
  if (bundleID) CFStringGetCString(bundleID, id, sizeof id, kCFStringEncodingUTF8);
  if (claim && bundleID) {
    CFStringRef scheme = CFStringCreateWithCString(NULL, claim, kCFStringEncodingUTF8);
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
    LSSetDefaultHandlerForURLScheme(scheme, bundleID);
    CFStringRef now = LSCopyDefaultHandlerForURLScheme(scheme);
    if (now) CFStringGetCString(now, claimed, sizeof claimed, kCFStringEncodingUTF8);
    if (now) CFRelease(now);
#pragma clang diagnostic pop
    CFRelease(scheme);
  }
  if (out) {
    FILE *f = fopen(out, "w");
    if (!f) return 1;
    fprintf(f, "pid=%d\nbundle=%s\nHOME=%s\nclaimed=%s\n", getpid(), id, getenv("HOME") ?: "", claimed);
    for (int i = 0; i < argc; i++) fprintf(f, "arg=%s\n", argv[i]);
    fclose(f);
  }
  if (stay) sleep((unsigned)stay);
  return 0;
}
