#!/bin/bash
# Installs the newest Muséa from GitHub into ~/Applications.
#   curl -fsSL https://raw.githubusercontent.com/KshitijDhariwal/musea/main/install.sh | bash
set -euo pipefail
[ "$(uname)" = "Darwin" ] || { echo "Muséa only runs on a Mac."; exit 1; }

URL="https://github.com/KshitijDhariwal/musea/releases/latest/download/Musea.zip"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

echo "Downloading Muséa…"
curl -fL --progress-bar "$URL" -o "$TMP/Musea.zip"
ditto -x -k "$TMP/Musea.zip" "$TMP/new"
NEW="$(find "$TMP/new" -maxdepth 1 -name '*.app' | head -1)"
[ -n "$NEW" ] || { echo "The download didn't contain the app. Try again later."; exit 1; }

pkill -x Musea 2>/dev/null && sleep 1 || true
pkill -x LockLyrics 2>/dev/null && sleep 1 || true
mkdir -p "$HOME/Applications"
rm -rf "$HOME/Applications/LockLyrics.app" "$HOME/Applications/Muséa.app"
mv "$NEW" "$HOME/Applications/Muséa.app"
xattr -dr com.apple.quarantine "$HOME/Applications/Muséa.app" 2>/dev/null || true
open "$HOME/Applications/Muséa.app"

echo "Done. Muséa is in your menu bar, a small circle with a wave."
echo "From now on it updates itself: menu bar icon → Check for Updates…"
