#!/usr/bin/env python3
"""Pin Unity's packages for an engine of this release (run by the pin-unity workflow).

Reads Unity's Windows Mono support .pkg and the com.unity.xr.openxr .tgz for the engine. It extracts
the files the installer uses (the ARM64 player, the ARM64 UWP UnityOpenXR.dll) plus their x64
counterparts, using the installer's own code. The x64 files must equal the reference hashes taken
from a Steam install of the game on this engine: that ties both packages to the build the game
shipped with. Prints SHA-256 pins for versions.env only if every check passes; exits 1 otherwise.
Names from the archives are printed escaped (ascii()), and any name with control characters fails.

`pin_unity.py urls <engine>` prints the two download URLs the installer uses for the engine.

usage: pin_unity.py <engine> <pkg> <tgz> <out dir> <x64 UnityPlayer.dll sha256> <x64 UnityOpenXR.dll sha256>
"""
import hashlib
import sys
import tarfile
from pathlib import Path, PurePosixPath

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "install"))
from bs_arm64 import openxr_patch, unity_pkg  # noqa: E402
from bs_arm64.fetch import OPENXR_MEMBER, PLAYER_FILES, PLAYER_VARIATION, openxr_url, player_url  # noqa: E402
from bs_arm64.pins import Pins  # noqa: E402

X64_PLAYER = "Variations/win64_player_nondevelopment_mono/UnityPlayer.dll"


def digests(data: bytes) -> tuple[str, str]:
    return hashlib.sha256(data).hexdigest(), hashlib.sha1(data).hexdigest()


def file_digests(path: Path) -> tuple[str, str]:
    sha256, sha1 = hashlib.sha256(), hashlib.sha1()
    with path.open("rb") as f:
        for chunk in iter(lambda: f.read(1 << 20), b""):
            sha256.update(chunk)
            sha1.update(chunk)
    return sha256.hexdigest(), sha1.hexdigest()


def safe_name(name: str) -> bool:
    return not any(ord(c) < 0x20 or ord(c) == 0x7f for c in name)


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
    print("--- checks against the game's Steam files")
    got = hashes.get(X64_PLAYER, ("missing", "missing"))
    if got[0] != ref_player:
        problems.append("the x64 UnityPlayer.dll doesn't match the Steam reference")
    print(f"x64 UnityPlayer.dll: {'MATCHES' if got[0] == ref_player else 'DOES NOT MATCH'} the Steam reference"
          f" (sha256 {got[0]}, sha1 {got[1]})")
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
    print(f"{key}_PKG_SHA256={pkg_sha256}")
    print(f'{key}_PLAYER_SHA256S="' + " ".join(f"{name}={hashes[rel][0]}" for rel, name in player.items()) + '"')
    print(f"{key}_OPENXR_TGZ_SHA256={tgz_sha256}")
    print(f"{key}_OPENXR_SHA256={digests(arm64)[0]}")
    print(f"{key}_OPENXR_PATCHED_SHA256={digests(openxr_patch.patch(arm64))[0]}")
    print()
    print("result: PASS")
    return 0


if __name__ == "__main__":
    sys.exit(main())
