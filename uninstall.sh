#!/bin/bash
# Removes what install.sh installed. Your clones and their data stay.
set -euo pipefail

PREFIX=${APPCLONE_PREFIX:-$HOME/.local}
LIB=$PREFIX/lib/appclone
LINK=$PREFIX/bin/appclone
APP=$HOME/Applications/AppClone.app
PROFILES="$HOME/Library/Application Support/AppClone/profiles"

if [ -n "$(ls -A "$PROFILES" 2>/dev/null || true)" ]; then
  echo "Your clones will stay, and will still open. Their data is in:"
  echo "  $PROFILES"
  echo "To remove clones too, stop here and run \`appclone remove <slug>\` for each one first."
fi
printf 'Uninstall AppClone? [y/N] '
read -r answer || answer=
case "$answer" in y|Y|yes) ;; *) echo "Nothing changed."; exit 1 ;; esac

if [ "$(readlink "$LINK" 2>/dev/null || true)" = "$LIB/appclone" ]; then rm "$LINK"; echo "Removed $LINK"; fi
if [ -d "$LIB" ]; then
  rm -f "$LIB/appclone" "$LIB/AppCloneLauncher"
  rmdir "$LIB" 2>/dev/null && echo "Removed $LIB" || echo "Kept $LIB: it has other files in it"
fi
if [ "$(/usr/libexec/PlistBuddy -c 'Print CFBundleIdentifier' "$APP/Contents/Info.plist" 2>/dev/null || true)" = local.appclone.app ]; then
  rm -rf "$HOME/Applications/AppClone.app"
  echo "Removed $APP"
fi
