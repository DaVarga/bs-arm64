#!/usr/bin/env python3
"""Pin Unity's packages for an engine of this release (run by the pin-unity workflow).

Reads Unity's Windows Mono support .pkg and the com.unity.xr.openxr .tgz for the engine. It extracts
the files the installer uses (the ARM64 player, the ARM64 UWP UnityOpenXR.dll) and the x64 player,
using the installer's own code, for the workflow's Authenticode check. Evidence it checks:
- the .pkg's TOC checksum and its Payload's archived checksum, which the .pkg signature covers
  (pkgutil checks that signature in the workflow's pkg-signature job);
- the .tgz's x64 UnityOpenXR.dll must equal the game's Steam-delivered copy (reference hash);
- whether any UnityPlayer.dll in the .pkg equals the game's (informational: a game may ship its own
  engine build).
Prints SHA-256 pins for versions.env only if every check here passes; exits 1 otherwise. The pins
still depend on the workflow's Authenticode step and pkg-signature job, which run after this, so
they are only good from a run where everything passed. Names from the archives are printed escaped
(ascii()), and any name with control characters fails.

`pin_unity.py urls <engine>` prints the two download URLs the installer uses for the engine.

usage: pin_unity.py <engine> <pkg> <tgz> <out dir> <x64 UnityPlayer.dll sha256> <x64 UnityOpenXR.dll sha256>
"""
import dataclasses
import hashlib
import struct
import sys
import tarfile
import xml.etree.ElementTree as ET
import zlib
from pathlib import Path, PurePosixPath

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "install"))
from bs_arm64 import openxr_patch, unity_pkg  # noqa: E402
from bs_arm64.fetch import OPENXR_MEMBER, PLAYER_FILES, PLAYER_VARIATION, openxr_url, player_url  # noqa: E402
from bs_arm64.pins import Engine, Pins  # noqa: E402

X64_PLAYER = "Variations/win64_player_nondevelopment_mono/UnityPlayer.dll"
# Checksums the .pkg may use; xar also allows md5 and others that are too weak to rely on.
CHECKSUM_ALGS = {"sha1", "sha256", "sha512"}
XAR_HEADER_ALGS = {0: "none", 1: "sha1", 2: "md5"}
MAX_TOC = 64 << 20  # far more than a TOC listing a handful of entries needs


def digests(data: bytes) -> tuple[str, str]:
    return hashlib.sha256(data).hexdigest(), hashlib.sha1(data).hexdigest()


def file_digests(path: Path) -> tuple[str, str]:
    sha256, sha1 = hashlib.sha256(), hashlib.sha1()
    with path.open("rb") as f:
        for chunk in iter(lambda: f.read(1 << 20), b""):
            sha256.update(chunk)
            sha1.update(chunk)
    return sha256.hexdigest(), sha1.hexdigest()


def scan_pkg(path: Path) -> tuple[list[str], list[str], dict[str, tuple[str, str]]]:
    """Check a xar .pkg's own integrity data and hash every UnityPlayer.dll in its payload.

    A .pkg's signature (checked by pkgutil on macOS) covers the table of contents (TOC) through the
    TOC checksum; the TOC holds the payload's archived checksum. Verifying both checksums here
    extends that signature to every file in the payload, signed or not (e.g. WindowsPlayer.exe).
    Only the .pkg's own entries Bom, PackageInfo and Scripts are left unchecked.
    Returns (report lines, problems, {member name: (sha256, sha1)} of each UnityPlayer.dll)."""
    lines, problems, players = [], [], {}
    with path.open("rb") as f:
        magic, header_size, _version, toc_len, toc_size, alg = struct.unpack(">4sHHQQI", f.read(28))
        if magic != b"xar!":
            return lines, ["the .pkg is not a xar archive"], players
        # The header names the TOC's checksum algorithm too (3: by name, after the fixed fields).
        # The TOC's own claim is unauthenticated until its checksum is checked, so both must agree.
        header_alg = XAR_HEADER_ALGS.get(alg, "")
        if alg == 3:
            header_alg = f.read(max(header_size - 28, 0)).split(b"\0")[0].decode("ascii", "replace").lower()
        f.seek(header_size)
        toc_z = f.read(toc_len)
        # The TOC is parsed before anything vouches for it, so cap what it may inflate to.
        inflater = zlib.decompressobj()
        toc_xml = inflater.decompress(toc_z, MAX_TOC)
        if not inflater.eof or len(toc_xml) != toc_size:
            return lines, [f"the .pkg TOC is truncated or not the {toc_size} bytes its header says"], players
        toc = ET.fromstring(toc_xml)
        heap = header_size + toc_len

        checksum = toc.find("toc/checksum")
        style = (checksum.get("style", "") if checksum is not None else "").lower()
        if checksum is None or style not in CHECKSUM_ALGS or style != header_alg:
            problems.append(f"the .pkg TOC has no usable checksum (TOC says {ascii(style)},"
                            f" header {ascii(header_alg)}; want one of {sorted(CHECKSUM_ALGS)})")
        else:
            f.seek(heap + int(checksum.findtext("offset")))
            stored = f.read(int(checksum.findtext("size")))
            ok = hashlib.new(style, toc_z).digest() == stored
            lines.append(f"TOC checksum ({style}): {'OK' if ok else 'MISMATCH'}")
            if not ok:
                problems.append("the .pkg TOC doesn't match its checksum")
        signature = toc.find("toc/signature")
        lines.append(f"TOC signature: {ascii(signature.get('style')) if signature is not None else 'none'}"
                     " (to be verified by pkgutil in the pkg-signature job)")
        if signature is None:
            problems.append("the .pkg is not signed")

        payload = next((entry for entry in toc.iter("file") if entry.findtext("name") in ("Payload", "Payload~")), None)
        data = payload.find("data") if payload is not None else None
        archived = data.find("archived-checksum") if data is not None else None
        style = (archived.get("style", "") if archived is not None else "").lower()
        if archived is None or style not in CHECKSUM_ALGS:
            problems.append(f"the .pkg Payload has no usable archived checksum ({ascii(style)})")
            return lines, problems, players
        encoding = data.find("encoding")
        encoding = encoding.get("style", "") if encoding is not None else ""
        f.seek(heap + int(data.findtext("offset")))
        first = f.read(2)
        f.seek(-len(first), 1)
        # The same rule as the installer's unity_pkg: Unity stores a gzip cpio raw
        # (application/octet-stream), and xar can compress it itself (gzip/zlib). A clear problem
        # line beats a zlib traceback for anything else.
        if "gzip" not in encoding and "zlib" not in encoding and first != b"\x1f\x8b":
            problems.append(f"the .pkg Payload is encoded as {ascii(encoding)}, which isn't gzip or zlib")
            return lines, problems, players
        raw = hashlib.new(style)
        length = int(data.findtext("length"))
        inflater = zlib.decompressobj(47)  # zlib or gzip header

        def stream():
            left = length
            while left:
                chunk = f.read(min(1 << 20, left))
                if not chunk:
                    raise EOFError("truncated payload")
                left -= len(chunk)
                raw.update(chunk)
                out = inflater.decompress(chunk)
                if out:
                    yield out
            tail = inflater.flush()
            if tail:
                yield tail

        chunks = stream()
        for name, mode, data_chunks in unity_pkg._cpio_members(chunks):
            if (mode & 0o170000) == 0o100000 and PurePosixPath(name).name == "UnityPlayer.dll":
                sha256, sha1 = hashlib.sha256(), hashlib.sha1()
                for piece in data_chunks():
                    sha256.update(piece)
                    sha1.update(piece)
                if name in players:  # a second copy would otherwise hide the first from the list
                    problems.append(f"{ascii(name)} appears twice in the .pkg payload")
                players[name] = (sha256.hexdigest(), sha1.hexdigest())
        for _ in chunks:  # the bytes after the cpio trailer count for the checksum too
            pass
        ok = raw.hexdigest() == archived.text.strip().lower()
        lines.append(f"Payload archived checksum ({style}): {'OK' if ok else 'MISMATCH'}")
        if not ok:
            problems.append("the .pkg Payload doesn't match its archived checksum")
    return lines, problems, players


def safe_name(name: str) -> bool:
    return not any(ord(c) < 0x20 or ord(c) == 0x7f for c in name)


def _sorted_players(engine: Engine) -> Engine:
    """The engine with its player pins in one order, so the comparison ignores versions.env's order."""
    return dataclasses.replace(engine, player_sha256s=tuple(sorted(engine.player_sha256s)))


def engine_or_exit(version: str):
    engine = Pins.load().engine(version)
    if engine is None:
        sys.exit(f"{version!r} is not in UNITY_VERSIONS")
    return engine


def main() -> int:
    if len(sys.argv) == 3 and sys.argv[1] == "urls":
        engine = engine_or_exit(sys.argv[2])
        print(player_url(engine))
        print(openxr_url(engine))
        return 0
    if len(sys.argv) != 7:
        sys.exit(__doc__.strip().splitlines()[-1])
    version, pkg, tgz, out = sys.argv[1], Path(sys.argv[2]), Path(sys.argv[3]), Path(sys.argv[4])
    ref_player, ref_openxr = sys.argv[5].lower(), sys.argv[6].lower()
    engine = engine_or_exit(version)
    key = "UNITY_" + version.replace(".", "_")
    problems = []

    # The .pkg: the four ARM64 player files install uses, plus the x64 UnityPlayer.dll, which is
    # extracted only so the workflow can check its signature (and compare it with the game's).
    player = {f"{PLAYER_VARIATION}/{name}": name for name in PLAYER_FILES}
    wanted = [*player, X64_PLAYER]
    with pkg.open("rb") as f:
        extracted = unity_pkg.extract(f, out / "pkg", wanted)
    if sorted(extracted) != sorted(wanted):
        problems.append(f"the .pkg gave {[ascii(name) for name in extracted]}, not exactly {wanted}")
    hashes = {rel: file_digests(out / "pkg" / rel) for rel in wanted if (out / "pkg" / rel).is_file()}

    # The .tgz: the ARM64 UWP plugin (what install patches) and every UnityOpenXR.dll, to find the x64 one
    openxr_dlls = {}
    with tarfile.open(tgz, "r:gz") as archive:
        for member in archive:
            if not safe_name(member.name):
                problems.append(f"control characters in .tgz member name {ascii(member.name)}")
                continue
            if member.isfile() and PurePosixPath(member.name).name == "UnityOpenXR.dll":
                if member.name in openxr_dlls:
                    problems.append(f"{ascii(member.name)} appears twice in the .tgz")
                    continue
                openxr_dlls[member.name] = archive.extractfile(member).read()
    arm64 = openxr_dlls.get(OPENXR_MEMBER)
    if arm64 is None:
        problems.append(f"no {OPENXR_MEMBER} in the .tgz")
    else:
        (out / "openxr").mkdir(parents=True, exist_ok=True)
        (out / "openxr/UnityOpenXR.arm64.dll").write_bytes(arm64)
        (out / "openxr/UnityOpenXR.arm64.patched.dll").write_bytes(openxr_patch.patch(arm64))

    pkg_sha256, pkg_sha1 = file_digests(pkg)
    tgz_sha256, tgz_sha1 = file_digests(tgz)
    print(f"engine {version}, OpenXR {engine.openxr_version}")
    print(f"{pkg.name}  sha256 {pkg_sha256}  sha1 {pkg_sha1}")
    print(f"{tgz.name}  sha256 {tgz_sha256}  sha1 {tgz_sha1}")
    print()
    print("--- .pkg integrity")
    pkg_lines, pkg_problems, players = scan_pkg(pkg)
    problems += pkg_problems
    for line in pkg_lines:
        print(line)
    print()
    print("--- checks against the game's Steam files")
    # Informational: a game may ship an engine build other than the stock player (the .pkg is
    # covered by its signature and Authenticode instead). Every variant is listed to find out.
    same = [name for name, (sha256, _) in players.items() if sha256 == ref_player]
    print(f"game's UnityPlayer.dll: {'same as ' + ', '.join(ascii(n) for n in same) if same else 'no UnityPlayer.dll in the .pkg is identical (informational)'}")
    print("every UnityPlayer.dll in the .pkg (sha256, sha1, name):")
    for name, (sha256, sha1) in sorted(players.items()):
        print(" ", sha256, sha1, ascii(name))
    x64 = [name for name, data in openxr_dlls.items() if digests(data)[0] == ref_openxr]
    if not x64:
        problems.append("no UnityOpenXR.dll in the .tgz matches the Steam reference")
    print(f"x64 UnityOpenXR.dll: {'MATCHES ' + ', '.join(ascii(n) for n in x64) if x64 else 'no match'}")
    print()
    print("--- every UnityOpenXR.dll in the .tgz (sha256, sha1, name)")
    for name, data in sorted(openxr_dlls.items()):
        print(*digests(data), ascii(name))
    print()
    print("--- extracted player files (sha256, sha1, name)")
    for rel, (sha256, sha1) in hashes.items():
        print(sha256, sha1, rel)
    print()
    if problems:
        print("problems:")
        for problem in problems:
            print("  " + problem)
        print("result: FAIL (no pins printed)")
        return 1
    print("--- pins (versions.env)")
    computed = Engine(version, engine.changeset, engine.openxr_version,
                      pkg_sha256=pkg_sha256,
                      player_sha256s=tuple((name, hashes[rel][0]) for rel, name in player.items()),
                      openxr_tgz_sha256=tgz_sha256,
                      openxr_sha256=digests(arm64)[0],
                      openxr_patched_sha256=digests(openxr_patch.patch(arm64))[0])
    print(f"{key}_PKG_SHA256={computed.pkg_sha256}")
    print(f'{key}_PLAYER_SHA256S="' + " ".join(f"{name}={sha}" for name, sha in computed.player_sha256s) + '"')
    print(f"{key}_OPENXR_TGZ_SHA256={computed.openxr_tgz_sha256}")
    print(f"{key}_OPENXR_SHA256={computed.openxr_sha256}")
    print(f"{key}_OPENXR_PATCHED_SHA256={computed.openxr_patched_sha256}")
    print()
    # The installer refuses anything that differs from versions.env, so a difference here (e.g.
    # after a change to openxr_patch, which changes the patched DLL's pin) would make every install
    # fail: catch it here, where the workflow runs on every change to the installer.
    if not engine.pinned():
        print(f"versions.env: no pins for {version} yet; add the ones above once every check passed")
    elif _sorted_players(computed) != _sorted_players(engine):
        print(f"versions.env: its {version} pins DIFFER from the ones above; update them (after checking why)")
        print("result: FAIL")
        return 1
    else:
        print(f"versions.env: its {version} pins match the ones above")
    print()
    # Printed before the signature checks run (later steps and jobs), so the wording must not
    # invite copying the pins from a run whose signature checks then failed.
    print("result: PASS here; use these pins only if the Authenticode step and pkg-signature job pass too")
    return 0


if __name__ == "__main__":
    sys.exit(main())
