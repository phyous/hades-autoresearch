#!/bin/zsh
# Install the bot mod into the local Hades install (idempotent). Vanilla RoomManager.lua is backed up.
set -e
S="$HOME/Library/Application Support/Steam/steamapps/common/Hades/Game.macOS.app/Contents/Resources/Content/Scripts"
R="$(cd "$(dirname "$0")/.." && pwd)"
BK="$HOME/workspace/hades-autoresearch-data/vanilla-scripts"
mkdir -p "$BK"; [ -f "$BK/RoomManager.lua" ] || cp "$S/RoomManager.lua" "$BK/"
cp "$BK/RoomManager.lua" "$S/RoomManager.lua"
printf '\nImport "BotMain.lua"\n' >> "$S/RoomManager.lua"
cp "$R/mod/BotMain.lua" "$S/BotMain.lua"
rm -f "$S/BotProbe.lua"
rm -rf /tmp/hbrepl; mkdir -p /tmp/hbrepl
echo "mod installed"
