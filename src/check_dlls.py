#!/usr/bin/env python3
"""Check that release DLLs are plain Windows ARM64 PE32+ images, linked reproducibly.

The PE header's machine type is ARM64 (0xaa64) for plain ARM64 and also for ARM64X (hybrid
ARM64/ARM64EC) images, so the header alone can't tell them apart. ARM64X and ARM64EC images carry
CHPE metadata (a non-zero CHPEMetadataPointer in the load configuration directory), and lld names
some of their sections .a64xrl / .hexpthk. The release is plain ARM64 only, so either fails the
check. MonoMod.Core.dll is managed code (IL) and is skipped.

The link timestamps (COFF header and debug directory) must be 0: they are the only bytes that
differed between two builds of the same pins, so a link route that misses build.sh's
timestamp flag shows up here instead of as an unexplained difference between two releases.

usage: check_dlls.py <dir> <dll>...
"""
import struct
import sys
from pathlib import Path

MANAGED = {'MonoMod.Core.dll'}
DEBUG = 6                        # data directory indices
LOAD_CONFIG = 10
CHPE_METADATA_POINTER = 0xc8     # offset in IMAGE_LOAD_CONFIG_DIRECTORY64
HYBRID_SECTIONS = {'.a64xrl', '.hexpthk'}   # sections lld only emits for ARM64X/ARM64EC


def problems(path: Path) -> list[str]:
    data = path.read_bytes()
    pe = struct.unpack_from('<I', data, 0x3c)[0]
    if data[pe:pe + 4] != b'PE\0\0':
        return ['not a PE image']
    machine, count = struct.unpack_from('<HH', data, pe + 4)
    opt_size = struct.unpack_from('<H', data, pe + 20)[0]
    opt = pe + 24
    if machine != 0xaa64:
        return [f'machine {machine:#x}, not ARM64 (0xaa64)']
    if struct.unpack_from('<H', data, opt)[0] != 0x20b:
        return ['not PE32+']
    headers = [opt + opt_size + i * 40 for i in range(count)]
    sections = [struct.unpack_from('<IIII', data, h + 8) for h in headers]
    hybrid = sorted({data[h:h + 8].rstrip(b'\0').decode('latin-1') for h in headers} & HYBRID_SECTIONS)
    if hybrid:
        return [f'ARM64X sections {", ".join(hybrid)}: a hybrid image, not plain ARM64']

    def offset(rva):
        for vsize, va, rawsize, raw in sections:
            if va <= rva < va + max(vsize, rawsize):
                return raw + rva - va
        return None

    found = []
    stamp = struct.unpack_from('<I', data, pe + 8)[0]
    if stamp:
        found.append(f'COFF header timestamp {stamp:#x}, not 0: linked without the reproducibility flag')
    rva, size = struct.unpack_from('<II', data, opt + 112 + DEBUG * 8)
    if rva:
        off = offset(rva)
        if off is None:
            found.append(f'debug directory RVA {rva:#x} is outside every section')
        else:
            for entry in range(off, off + size - 27, 28):   # IMAGE_DEBUG_DIRECTORY entries
                stamp = struct.unpack_from('<I', data, entry + 4)[0]
                if stamp:
                    found.append(f'debug directory timestamp {stamp:#x}, not 0')
                    break

    rva, size = struct.unpack_from('<II', data, opt + 112 + LOAD_CONFIG * 8)
    if not rva:
        return found
    off = offset(rva)
    if off is None:
        return found + [f'load config RVA {rva:#x} is outside every section']
    struct_size = struct.unpack_from('<I', data, off)[0]
    if struct_size >= CHPE_METADATA_POINTER + 8:
        chpe = struct.unpack_from('<Q', data, off + CHPE_METADATA_POINTER)[0]
        if chpe:
            found.append(f'CHPE metadata at {chpe:#x}: an ARM64X/ARM64EC image, not plain ARM64')
    return found


def main() -> None:
    if len(sys.argv) < 3:
        sys.exit(__doc__.strip().splitlines()[-1])
    root = Path(sys.argv[1])
    bad = []
    for name in sys.argv[2:]:
        if name in MANAGED:
            continue
        bad += [f'{name}: {p}' for p in problems(root / name)]
    if bad:
        sys.exit('release DLL check failed:\n  ' + '\n  '.join(bad))
    print(f'{len(sys.argv) - 2 - len(MANAGED & set(sys.argv[2:]))} DLLs are plain ARM64 with zero link timestamps')


if __name__ == '__main__':
    main()
