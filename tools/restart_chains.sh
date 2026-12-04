#!/bin/zsh
# Restart the God Mode chain driver with the current mod/Bot.lua (chain saves persist).
for p in $(pgrep -f "tools/godmode_chain.py"); do [ "$p" != "$$" ] && [ "$p" != "$PPID" ] && kill $p; done
sleep 1
for p in $(pgrep -x Game.macOS); do
  inst=$(ps eww -o command= -p $p | grep -o 'HADESBOT_INST=[0-9]*' | cut -d= -f2)
  if [ -n "$inst" ] && [ "$inst" -ge 100 ]; then kill -9 $p; fi
done
cd "$(dirname "$0")/.."
nohup python3 tools/godmode_chain.py --chains 4 --sim 3 --seed-base ${1:-9500} >> /tmp/godmode.txt 2>&1 &
echo "chains restarted"
