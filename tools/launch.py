#!/usr/bin/env python3
"""Launch Hades directly (no Steam UI) under a pty so Lua print() is line-buffered.

Writes full stdout to --log and echoes lines starting with 'BOT' to our stdout.
"""
import argparse, os, pty, select, signal, subprocess, sys, time

GAME = os.path.expanduser(
    "~/Library/Application Support/Steam/steamapps/common/Hades/Game.macOS.app/Contents/MacOS/Game.macOS")

def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--log", default="/tmp/hades_game.log")
    ap.add_argument("--timeout", type=float, default=0, help="kill after N seconds (0 = never)")
    ap.add_argument("--quiet", action="store_true")
    a = ap.parse_args()
    subprocess.run(["pkill", "-9", "-f", "Game.macOS.app/Contents/MacOS/Game.macOS"], check=False)
    subprocess.run(["pkill", "-9", "-x", "Game.macOS"], check=False)
    env = dict(os.environ, SteamAppId="1145360", SteamGameId="1145360",
               DYLD_INSERT_LIBRARIES=os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "native", "hadesbot.dylib"))
    master, slave = pty.openpty()
    p = subprocess.Popen([GAME], cwd=os.path.dirname(GAME), stdout=slave, stderr=slave,
                         stdin=subprocess.DEVNULL, env=env, start_new_session=True)
    os.close(slave)
    t0 = time.time(); buf = b""
    with open(a.log, "wb") as log:
        try:
            while True:
                if a.timeout and time.time() - t0 > a.timeout:
                    break
                r, _, _ = select.select([master], [], [], 1.0)
                if not r:
                    if p.poll() is not None:
                        break
                    continue
                try:
                    chunk = os.read(master, 65536)
                except OSError:
                    break
                if not chunk:
                    break
                log.write(chunk); log.flush()
                buf += chunk
                *lines, buf = buf.split(b"\n")
                for ln in lines:
                    if ln.startswith(b"BOT") and not a.quiet:
                        sys.stdout.write(ln.decode("utf-8", "replace").rstrip("\r") + "\n"); sys.stdout.flush()
        finally:
            if p.poll() is None:
                try:
                    os.killpg(p.pid, signal.SIGKILL)
                except PermissionError:
                    p.kill()
    print(f"game exited rc={p.poll()} after {time.time()-t0:.0f}s")

if __name__ == "__main__":
    main()
