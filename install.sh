#!/bin/bash
# Builds AppClone on this Mac and installs it for you only. No sudo.
#
#   ./install.sh             the `appclone` command
#   ./install.sh --with-app  also AppClone.app, in ~/Applications
#
# The command goes in ~/.local; set APPCLONE_PREFIX to use another folder.
set -euo pipefail
cd "$(dirname "$0")"

WITH_APP=
case "${1:-}" in
  "") ;;
  --with-app) WITH_APP=1 ;;
  *) echo "usage: ./install.sh [--with-app]" >&2; exit 2 ;;
esac

fail() { echo "install.sh: $*" >&2; exit 1; }
[ "$(uname)" = Darwin ] || fail "AppClone only works on macOS"
[ "$(sw_vers -productVersion | cut -d. -f1)" -ge 13 ] || fail "needs macOS 13 or later"
xcode-select -p >/dev/null 2>&1 || fail "needs Apple's Command Line Tools. Run: xcode-select --install"

PREFIX=${APPCLONE_PREFIX:-$HOME/.local}
LIB=$PREFIX/lib/appclone
LINK=$PREFIX/bin/appclone
APP=$HOME/Applications/AppClone.app

# Never replace something that isn't ours.
if [ -e "$LINK" ] || [ -L "$LINK" ]; then
  [ "$(readlink "$LINK" || true)" = "$LIB/appclone" ] || fail "$LINK already exists and isn't from this installer"
fi
if [ "$(/usr/libexec/PlistBuddy -c 'Print CFBundleIdentifier' "$APP/Contents/Info.plist" 2>/dev/null || true)" = local.appclone.app ]; then
  # Update both, or each would call the other's clones out of date.
  WITH_APP=1
  ! pgrep -qf "^$APP/Contents/MacOS/AppCloneApp" || fail "quit AppClone first, then run this again"
elif [ -n "$WITH_APP" ] && [ -e "$APP" ]; then
  fail "$APP already exists and isn't AppClone"
fi

echo "Building. The first time takes a few minutes and downloads one Apple library."
swift build -c release --product appclone
swift build -c release --product AppCloneLauncher
BIN=$(swift build -c release --show-bin-path)
[ -z "$WITH_APP" ] || ./scripts/make_app.sh

mkdir -p "$LIB" "$PREFIX/bin"
for f in appclone AppCloneLauncher; do
  # Moved into place, because macOS can kill a program whose file is overwritten.
  cp "$BIN/$f" "$LIB/$f.new"
  mv -f "$LIB/$f.new" "$LIB/$f"
done
ln -sfn "$LIB/appclone" "$LINK"
"$LINK" templates >/dev/null || fail "the installed command doesn't run"
echo "Installed $LINK"

if [ -n "$WITH_APP" ]; then
  mkdir -p "$HOME/Applications"
  rm -rf "$HOME/Applications/AppClone.app"
  cp -R .build/AppClone.app "$HOME/Applications/AppClone.app"
  echo "Installed $APP"
fi

case ":$PATH:" in
  *":$PREFIX/bin:"*) echo "Try: appclone templates" ;;
  *) echo
     echo "$PREFIX/bin isn't in your PATH yet. Add it, then open a new terminal:"
     echo "  echo 'export PATH=\"$PREFIX/bin:\$PATH\"' >> ~/.zshrc" ;;
esac
