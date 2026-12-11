#!/usr/bin/env python3
"""insert_first.py BINARY NAME BEFORE: add LC_LOAD_WEAK_DYLIB NAME just before the load command of the dylib whose
path ends with BEFORE (so it initializes before it). Thin arm64 Mach-O only; uses the header padding."""
import struct, sys
path, name, before = sys.argv[1:4]
b = bytearray(open(path, 'rb').read())
magic, cpu, sub, ftype, ncmds, sizeofcmds, flags, res = struct.unpack_from('<IiiIIIII', b, 0)
assert magic == 0xfeedfacf, 'not a thin 64-bit Mach-O'
off, at, first_sect = 32, None, None
for _ in range(ncmds):
    cmd, size = struct.unpack_from('<II', b, off)
    if cmd in (0xc, 0x80000018):
        noff = struct.unpack_from('<I', b, off + 8)[0]
        n = bytes(b[off + noff: off + size]).split(b'\0')[0].decode()
        if n == name: sys.exit('already there')
        if n.endswith(before) and at is None: at = off
    if cmd == 0x19:  # LC_SEGMENT_64: its sections' file offsets bound the header padding
        nsects = struct.unpack_from('<I', b, off + 64)[0]
        for s in range(nsects):
            so = struct.unpack_from('<I', b, off + 72 + s * 80 + 48)[0]
            if so and (first_sect is None or so < first_sect): first_sect = so
    off += size
assert at is not None, 'no ' + before
raw = name.encode() + b'\0'
size = (24 + len(raw) + 7) & ~7
lc = struct.pack('<IIIIII', 0x80000018, size, 24, 2, 0, 0) + raw + b'\0' * (size - 24 - len(raw))
end = 32 + sizeofcmds
assert end + size <= first_sect, 'no room in the header padding'
b[at:end + size] = lc + b[at:end]
struct.pack_into('<II', b, 16, ncmds + 1, sizeofcmds + size)
open(path, 'wb').write(b)
print('inserted', name, 'before', before)
