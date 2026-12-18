#!/usr/bin/env python3
"""Check that steam_api64.dll exports every function the Steamworks SDK headers declare.

Every `S_API ... name(` declaration in the SDK's headers is a flat-API entry point a game may
import; a missing one makes the game fail to load or crash on first use. SteamEncryptedAppTicket_*
functions are skipped: they live in Valve's separate sdkencryptedappticket library.

usage: check_exports.py <steam_api64.dll> <steamworks_sdk dir>
"""
import re
import struct
import sys
from pathlib import Path

# Declared in the SDK headers but exported by Valve's separate sdkencryptedappticket library, so
# steam_api64.dll needn't provide them.
SKIP_PREFIX = 'SteamEncryptedAppTicket_'
DECL = re.compile(r'^\s*S_API\b[^;{(]*?\b([A-Za-z_]\w*)\s*\(', re.M)


def declared(sdk: Path) -> set[str]:
    names = set()
    for header in sorted(sdk.glob('*.h')):
        text = header.read_text(encoding='latin-1')
        text = re.sub(r'/\*.*?\*/', ' ', text, flags=re.S)
        text = re.sub(r'//[^\n]*', '', text)
        names.update(name for name in DECL.findall(text) if not name.startswith(SKIP_PREFIX))
    return names


def exported(dll: Path) -> set[str]:
    data = dll.read_bytes()
    pe = struct.unpack_from('<I', data, 0x3c)[0]
    if data[pe:pe + 4] != b'PE\0\0':
        sys.exit(f'{dll}: not a PE image')
    count, opt_size = struct.unpack_from('<H', data, pe + 6)[0], struct.unpack_from('<H', data, pe + 20)[0]
    opt = pe + 24
    if struct.unpack_from('<H', data, opt)[0] != 0x20b:
        sys.exit(f'{dll}: not PE32+')
    sections = [struct.unpack_from('<IIII', data, opt + opt_size + i * 40 + 8) for i in range(count)]

    def offset(rva):
        for vsize, va, rawsize, raw in sections:
            if va <= rva < va + max(vsize, rawsize):
                return raw + rva - va
        sys.exit(f'{dll}: invalid RVA {rva:#x}')

    export_rva = struct.unpack_from('<I', data, opt + 112)[0]
    if not export_rva:
        return set()
    exp = offset(export_rva)
    number_of_names, names_rva = struct.unpack_from('<I', data, exp + 24)[0], struct.unpack_from('<I', data, exp + 32)[0]
    names = set()
    for i in range(number_of_names):
        name = offset(struct.unpack_from('<I', data, offset(names_rva) + i * 4)[0])
        names.add(data[name:data.index(b'\0', name)].decode('ascii'))
    return names


def main() -> None:
    if len(sys.argv) != 3:
        sys.exit(__doc__.strip().splitlines()[-1])
    dll, sdk = Path(sys.argv[1]), Path(sys.argv[2])
    want, have = declared(sdk), exported(dll)
    if len(want) < 1000:
        sys.exit(f'{sdk}: only {len(want)} S_API declarations found; header parsing is broken')
    missing = sorted(want - have)
    if missing:
        sys.exit(f'{dll.name} misses {len(missing)} of {len(want)} SDK functions: ' + ', '.join(missing))
    print(f'{dll.name}: exports all {len(want)} SDK functions ({len(have)} exports in total)')


if __name__ == '__main__':
    main()
