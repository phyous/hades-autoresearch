#!/bin/zsh
# Restore vanilla game scripts and the player's own profile selection (undo install_mod.sh + bot profile).
set -e
S="$HOME/Library/Application Support/Steam/steamapps/common/Hades/Game.macOS.app/Contents/Resources/Content/Scripts"
SAVE="$HOME/Library/Application Support/Supergiant Games/Hades"
DATA="$HOME/workspace/hades-autoresearch-data"
cp "$DATA/vanilla-scripts/RoomManager.lua" "$S/RoomManager.lua"
rm -f "$S/BotMain.lua" "$S/BotProbe.lua"
mkdir -p "$DATA/bot-profile"
for f in "$SAVE"/Profile2*; do [ -e "$f" ] && mv "$f" "$DATA/bot-profile/"; done
printf 'SGB1\x08\x00\x00\x00Profile1' > "$SAVE/activeProfile"
echo "mod uninstalled; activeProfile -> Profile1; bot profile files moved to $DATA/bot-profile"
