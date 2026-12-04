"""Minimal luabins decoder (format used by Hades saves)."""
import struct

def load(buf):
    o = 0
    def val():
        nonlocal o
        t = buf[o:o+1]; o += 1
        if t == b'-': return None
        if t == b'0': return False
        if t == b'1': return True
        if t == b'N':
            v = struct.unpack_from('<d', buf, o)[0]; o += 8
            return int(v) if v.is_integer() else v
        if t == b'S':
            n = struct.unpack_from('<I', buf, o)[0]; o += 4
            s = buf[o:o+n].decode('utf-8', 'replace'); o += n; return s
        if t == b'T':
            na, nh = struct.unpack_from('<II', buf, o); o += 8
            d = {}
            for _ in range(na + nh):
                k = val(); d[k] = val()
            return d
        raise ValueError(f'bad tag {t!r} at {o-1}')
    n = buf[o]; o += 1
    return [val() for _ in range(n)]
