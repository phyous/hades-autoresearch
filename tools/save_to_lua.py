#!/usr/bin/env python3
"""Convert a Hades .sav (SGB1, v16) into a Lua chunk returning the raw luabins string.

The game's own Lua `Load(data)` (Main.lua) restores globals from luabins bytes, so the
mod can do: Load(loadfile(path)()). Also prints the header for inspection.
usage: uv run --with lz4 tools/save_to_lua.py Profile1.sav out.lua
"""
import struct, sys
import lz4.block

def parse(buf):
    o = 0
    def u32():
        nonlocal o; v = struct.unpack_from("<I", buf, o)[0]; o += 4; return v
    def u64():
        nonlocal o; v = struct.unpack_from("<Q", buf, o)[0]; o += 8; return v
    def u8():
        nonlocal o; v = buf[o]; o += 1; return v
    def s():
        nonlocal o; n = u32(); v = buf[o:o+n].decode("utf-8", "replace"); o += n; return v
    assert buf[:4] == b"SGB1", buf[:4]; o = 4
    h = {"checksum": u32(), "version": u32(), "timestamp": u64(), "location": s(),
         "runs": u32(), "meta_points": u32(), "shrine_points": u32(),
         "god_mode": u8(), "hell_mode": u8()}
    h["lua_keys"] = [s() for _ in range(u32())]
    h["current_map"] = s(); h["next_map"] = s()
    n = u32(); comp = buf[o:o+n]; o += n
    h["trailing_bytes"] = len(buf) - o
    return h, comp

def main():
    src, dst = sys.argv[1], sys.argv[2]
    h, comp = parse(open(src, "rb").read())
    for size in (2**24, 2**25, 2**26):
        try:
            raw = lz4.block.decompress(comp, uncompressed_size=size); break
        except Exception as e:
            err = e
    else:
        raise err
    for k, v in h.items():
        print(f"{k}: {v if k != 'lua_keys' else len(v)}")
    print("luabins bytes:", len(raw))
    # Lua string literal with decimal escapes (binary safe)
    parts = []
    for b in raw:
        c = chr(b)
        if 32 <= b < 127 and c not in '\\"':
            parts.append(c)
        else:
            parts.append("\\%03d" % b)
    with open(dst, "w") as f:
        f.write('return "' + "".join(parts) + '"\n')
    print("wrote", dst)

if __name__ == "__main__":
    main()
