#!/usr/bin/env python3
"""drop-load.py MACHO NAME...: removes the LC_LOAD_DYLIB / LC_LOAD_WEAK_DYLIB commands whose library path ends in
/NAME from a thin arm64 Mach-O (the app is re-signed afterwards). Used for zxPluginsInject.dylib (Piko carries the
sideload fix itself) and libbhFLEX.dylib (shipped as libbhFLEX-lazy.dylib, loaded only in Debug mode).
Library ordinals count the dylib load commands, so the chained-fixup imports are renumbered to match; an import bound
to a dropped library, or a binary that binds through LC_DYLD_INFO opcodes, is refused (exit 1, file untouched)."""
import struct
import sys

LC_LOAD_DYLIB, LC_LOAD_WEAK_DYLIB, LC_REEXPORT_DYLIB, LC_LOAD_UPWARD_DYLIB, LC_LAZY_LOAD_DYLIB = \
    0xC, 0x80000018, 0x8000001F, 0x80000023, 0x20
DYLIB_CMDS = {LC_LOAD_DYLIB, LC_LOAD_WEAK_DYLIB, LC_REEXPORT_DYLIB, LC_LOAD_UPWARD_DYLIB, LC_LAZY_LOAD_DYLIB}
LC_DYLD_INFO, LC_DYLD_INFO_ONLY, LC_DYLD_CHAINED_FIXUPS = 0x22, 0x80000022, 0x80000034


def fail(msg):
    sys.exit(f'drop-load: {msg}')


def renumber_imports(data, fixups_off, fixups_size, ordmap):
    """Rewrites each import's library ordinal through ordmap (old 1-based -> new); special ordinals (<= 0) stay."""
    if fixups_off + 28 > len(data) or fixups_off + fixups_size > len(data):
        fail('LC_DYLD_CHAINED_FIXUPS is out of the file')
    _ver, _starts, imp_off, _sym, count, fmt, _symfmt = struct.unpack_from('<7I', data, fixups_off)
    width = {1: 4, 2: 8, 3: 16}.get(fmt) or fail(f'unknown chained import format {fmt}')
    base = fixups_off + imp_off
    if imp_off > fixups_size or count * width > fixups_size - imp_off:
        fail('chained imports run past LC_DYLD_CHAINED_FIXUPS')
    changed = 0
    for i in range(count):
        o = base + i * width
        if fmt == 3:
            word = struct.unpack_from('<I', data, o)[0]
            ordinal, bits, special = word & 0xFFFF, 16, 0xFFF0
        else:
            word = struct.unpack_from('<I', data, o)[0]
            ordinal, bits, special = word & 0xFF, 8, 0xF0
        if ordinal == 0 or ordinal >= special:   # self / main executable / flat / weak lookup
            continue
        new = ordmap.get(ordinal)
        if new is None:
            fail(f'import {i} binds to library ordinal {ordinal}, which is dropped or does not exist')
        if new != ordinal:
            mask = (1 << bits) - 1
            struct.pack_into('<I', data, o, (word & ~mask) | new)
            changed += 1
    return changed


def main():
    path, names = sys.argv[1], set(sys.argv[2:])
    data = bytearray(open(path, 'rb').read())
    if len(data) < 32:
        fail(f'{path}: too short')
    magic, _cpu, _sub, _ftype, ncmds, sizeofcmds, _flags, _res = struct.unpack_from('<IiiIIIII', data, 0)
    if magic != 0xFEEDFACF:
        fail(f'{path}: not a thin 64-bit Mach-O')
    start = 32
    if start + sizeofcmds > len(data):
        fail('load commands run past the file')
    kept, dropped, off = [], [], start
    ordmap, old_ord, new_ord, fixups = {}, 0, 0, None
    for _ in range(ncmds):
        if off + 8 > start + sizeofcmds:
            fail('load command header out of bounds')
        cmd, size = struct.unpack_from('<II', data, off)
        if size < 8 or off + size > start + sizeofcmds:
            fail(f'load command 0x{cmd:x} has a bad size')
        raw = bytes(data[off:off + size])
        if cmd in (LC_DYLD_INFO, LC_DYLD_INFO_ONLY):
            fail(f'{path}: binds through LC_DYLD_INFO opcodes; renumbering those is not supported')
        if cmd == LC_DYLD_CHAINED_FIXUPS:
            fixups = struct.unpack_from('<II', raw, 8)
        if cmd in DYLIB_CMDS:
            old_ord += 1
            name_off = struct.unpack_from('<I', raw, 8)[0]
            if name_off < 24 or name_off >= size:  # the name follows struct dylib_command (24 bytes)
                fail('dylib name offset out of bounds')
            lib = raw[name_off:].split(b'\0', 1)[0].decode()
            if cmd in (LC_LOAD_DYLIB, LC_LOAD_WEAK_DYLIB) and lib.rsplit('/', 1)[-1] in names:
                dropped.append(lib)
                off += size
                continue
            new_ord += 1
            ordmap[old_ord] = new_ord
        kept.append(raw)
        off += size
    if dropped and any(k != v for k, v in ordmap.items()):
        if fixups is None:
            fail(f'{path}: ordinals shift but there is no LC_DYLD_CHAINED_FIXUPS to renumber')
        n = renumber_imports(data, fixups[0], fixups[1], ordmap)
        print(f'renumbered {n} imports')
    elif dropped and fixups is not None:
        renumber_imports(data, fixups[0], fixups[1], ordmap)   # still refuses imports bound to a dropped library
    body = b''.join(kept)
    data[start:start + sizeofcmds] = body + b'\0' * (sizeofcmds - len(body))
    struct.pack_into('<II', data, 16, len(kept), len(body))
    open(path, 'wb').write(data)
    for lib in dropped:
        print(f'dropped {lib}')


if __name__ == '__main__':
    main()
