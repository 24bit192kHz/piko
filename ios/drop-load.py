#!/usr/bin/env python3
"""drop-load.py MACHO NAME...: removes the LC_LOAD_DYLIB / LC_LOAD_WEAK_DYLIB commands whose library path ends in
/NAME from a thin arm64 Mach-O (the app is re-signed afterwards). Used for zxPluginsInject.dylib (Piko carries the
sideload fix itself) and libbhFLEX.dylib (shipped as libbhFLEX-lazy.dylib, loaded only in Debug mode)."""
import struct
import sys

LC_LOAD_DYLIB, LC_LOAD_WEAK_DYLIB = 0xC, 0x80000018


def main():
    path, names = sys.argv[1], set(sys.argv[2:])
    data = bytearray(open(path, 'rb').read())
    magic, _cpu, _sub, _ftype, ncmds, sizeofcmds, _flags, _res = struct.unpack_from('<IiiIIIII', data, 0)
    if magic != 0xFEEDFACF:
        sys.exit(f'{path}: not a thin 64-bit Mach-O')
    start = 32
    kept, dropped, off = [], [], start
    for _ in range(ncmds):
        cmd, size = struct.unpack_from('<II', data, off)
        raw = bytes(data[off:off + size])
        if cmd in (LC_LOAD_DYLIB, LC_LOAD_WEAK_DYLIB):
            name_off = struct.unpack_from('<I', raw, 8)[0]
            lib = raw[name_off:].split(b'\0', 1)[0].decode()
            if lib.rsplit('/', 1)[-1] in names:
                dropped.append(lib)
                off += size
                continue
        kept.append(raw)
        off += size
    body = b''.join(kept)
    data[start:start + sizeofcmds] = body + b'\0' * (sizeofcmds - len(body))
    struct.pack_into('<II', data, 16, len(kept), len(body))
    open(path, 'wb').write(data)
    for lib in dropped:
        print(f'dropped {lib}')


if __name__ == '__main__':
    main()
