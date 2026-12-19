"""The parts we may not redistribute, downloaded from Unity's servers into the cache:
the Windows ARM64 player of the game's Unity version, and Unity's OpenXR plugin (ARM64)."""
import hashlib
import http.client
import shutil
import struct
import tarfile
import urllib.error
import urllib.parse
import urllib.request
import xml.etree.ElementTree as ET
import zlib
from dataclasses import dataclass
from pathlib import Path

from . import openxr_patch, unity_pkg
from .errors import Code, Error
from .output import out
from .pins import Engine

PLAYER_VARIATION = "Variations/win_arm64_player_nondevelopment_mono"
PLAYER_FILES = ("WindowsPlayer.exe", "UnityPlayer.dll", "UnityCrashHandler64.exe",
                "MonoBleedingEdge/EmbedRuntime/mono-2.0-bdwgc.dll")
OPENXR_MEMBER = "package/Runtime/universalwindows/arm64/UnityOpenXR.dll"
# What a damaged or cut-off package or download raises while it is read; reported as
# DOWNLOAD_FAILED, so BSManager gets an error code instead of a traceback.
READ_ERRORS = (ValueError, EOFError, OSError, struct.error, zlib.error, ET.ParseError, http.client.HTTPException)


@dataclass(frozen=True)
class Fetched:
    player: Path     # dir with PLAYER_FILES
    openxr: Path     # patched UnityOpenXR.dll


def player_url(engine: Engine) -> str:
    """Unity's download of the engine's Windows Mono support package (holds the ARM64 player)."""
    return (f"https://download.unity3d.com/download_unity/{engine.changeset}/MacEditorTargetInstaller/"
            f"UnitySetup-Windows-Mono-Support-for-Editor-{engine.version}.pkg")


def openxr_url(engine: Engine) -> str:
    """Unity's package registry download of the engine's com.unity.xr.openxr version."""
    return ("https://download.packages.unity.com/com.unity.xr.openxr/-/"
            f"com.unity.xr.openxr-{engine.openxr_version}.tgz")


def fetch(cache: Path, engine: Engine, unity_src: str | None = None,
          openxr_src: str | None = None) -> Fetched:
    """Fetch an engine's missing or mismatched files; optionally read each package from a local path
    or HTTPS URL.

    Everything is checked against the engine's SHA-256 pins: each package as it streams in (so a
    mirror, proxy or local copy can't substitute other files), and the cached files on every run (a
    cache that doesn't match is fetched again). Nothing that fails a check is kept."""
    if not engine.pinned():
        raise Error(Code.DOWNLOAD_FAILED, f"versions.env has no SHA-256 pins for Unity {engine.version}; "
                                          "this release can't install it")
    cache.mkdir(parents=True, exist_ok=True)
    player = cache / f"unity-{engine.version}"
    pinned_players = dict(engine.player_sha256s)
    if set(pinned_players) != set(PLAYER_FILES):
        raise Error(Code.DOWNLOAD_FAILED, f"versions.env pins {sorted(pinned_players)} for Unity "
                                          f"{engine.version}, not the player files {sorted(PLAYER_FILES)}")
    if player.is_symlink() or (player.exists() and _mismatched(player / PLAYER_VARIATION, pinned_players)):
        out.log(f"cached Unity {engine.version} player doesn't match its pins; fetching it again")
        _remove(player)
    if not player.exists():
        out.log(f"Unity {engine.version} Windows ARM64 player (streams the ~500 MB package, keeps ~40 MB)")
        source = unity_src or player_url(engine)
        tmp = player.with_name(player.name + ".tmp")
        _remove(tmp)
        try:
            with _open_source(source) as response:
                stream = _Hashing(response)
                try:
                    unity_pkg.extract(stream, tmp, [f"{PLAYER_VARIATION}/{f}" for f in PLAYER_FILES], out.progress)
                    stream.drain()
                except READ_ERRORS as e:
                    raise Error(Code.DOWNLOAD_FAILED, f"reading {source} failed: {e}") from e
            missing = [f for f in PLAYER_FILES if not (tmp / PLAYER_VARIATION / f).is_file()]
            if missing:
                raise Error(Code.DOWNLOAD_FAILED, f"{source} has no {', '.join(missing)}")
            _check(source, f"Unity's {engine.version} package", stream.sha256(), engine.pkg_sha256)
            bad = _mismatched(tmp / PLAYER_VARIATION, pinned_players)
            if bad:
                raise Error(Code.DOWNLOAD_FAILED, f"{', '.join(bad)} from {source} don't match their pinned SHA-256")
        except BaseException:  # interrupted or failed: never leave unverified files behind
            _remove(tmp)
            raise
        tmp.rename(player)

    openxr = cache / f"unity-openxr-{engine.openxr_version}" / "UnityOpenXR.dll"
    if openxr.is_file() and _sha256(openxr.read_bytes()) != engine.openxr_patched_sha256:
        out.log(f"cached Unity OpenXR {engine.openxr_version} plugin doesn't match its pin; fetching it again")
        openxr.unlink()
    if not openxr.is_file():
        out.log(f"Unity OpenXR {engine.openxr_version} ARM64 plugin")
        source = openxr_src or openxr_url(engine)
        uwp_dll = None
        with _open_source(source) as response:
            stream = _Hashing(response)
            try:
                with tarfile.open(fileobj=stream, mode="r|gz") as tgz:
                    for member in tgz:
                        member_file = tgz.extractfile(member) if member.name == OPENXR_MEMBER else None
                        if member_file:
                            with member_file:
                                uwp_dll = member_file.read()
                            break
                stream.drain()
            except (tarfile.TarError, *READ_ERRORS) as e:
                raise Error(Code.DOWNLOAD_FAILED, f"reading {source} failed: {e}") from e
        if uwp_dll is None:
            raise Error(Code.DOWNLOAD_FAILED, f"{source} has no {OPENXR_MEMBER}")
        _check(source, f"Unity's OpenXR {engine.openxr_version} package", stream.sha256(), engine.openxr_tgz_sha256)
        _check(source, f"its {OPENXR_MEMBER}", _sha256(uwp_dll), engine.openxr_sha256)
        try:
            patched = openxr_patch.patch(uwp_dll)
        except (ValueError, struct.error) as e:
            raise Error(Code.DOWNLOAD_FAILED, f"patching UnityOpenXR.dll from {source} failed: {e}") from e
        # The patch is deterministic, so its output is pinned too: the cache check above needs it.
        _check(source, "the patched UnityOpenXR.dll", _sha256(patched), engine.openxr_patched_sha256)
        openxr.parent.mkdir(parents=True, exist_ok=True)
        _remove(openxr.with_suffix(".tmp"))
        openxr.with_suffix(".tmp").write_bytes(patched)
        openxr.with_suffix(".tmp").rename(openxr)

    out.log(f"fetched into {cache}")
    return Fetched(player=player / PLAYER_VARIATION, openxr=openxr)


def _remove(path: Path) -> None:
    """Remove a cache entry whatever it is; a symlink is removed itself, never what it points to."""
    if path.is_symlink() or path.is_file():
        path.unlink()
    elif path.exists():
        shutil.rmtree(path)


def _sha256(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def _file_sha256(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as f:
        for chunk in iter(lambda: f.read(1 << 20), b""):
            digest.update(chunk)
    return digest.hexdigest()


def _mismatched(directory: Path, pinned: dict[str, str]) -> list[str]:
    """The player files in directory that are missing or don't match their pins."""
    return [name for name, sha in pinned.items()
            if not (directory / name).is_file() or _file_sha256(directory / name) != sha]


def _check(source: str, what: str, got: str, pinned: str) -> None:
    if got != pinned:
        raise Error(Code.DOWNLOAD_FAILED, f"{source}: {what} has SHA-256 {got}, not the pinned {pinned}; "
                                          "refusing to use it")


class _Hashing:
    """Read-through SHA-256 of everything read from a stream (the extractors read it sequentially)."""

    def __init__(self, f):
        self.f = f
        self.digest = hashlib.sha256()

    def read(self, n: int = -1) -> bytes:
        data = self.f.read(n)
        self.digest.update(data)
        return data

    def drain(self) -> None:
        """Read what the extractor didn't need: the pin covers the whole file."""
        while self.read(1 << 20):
            pass

    def sha256(self) -> str:
        return self.digest.hexdigest()


# Downloads and their redirects must stay on HTTPS. Plain HTTP only to a server on this machine
# (tests, or a local server the user runs on purpose), and a redirect may only go there from a
# download that started there, so a remote server can't send the installer to a local service.
LOOPBACK = {"127.0.0.1", "::1", "localhost"}


def _is_https(url: str) -> bool:
    try:
        return urllib.parse.urlsplit(url).scheme == "https"
    except ValueError:
        return False


def _is_loopback_http(url: str) -> bool:
    try:
        parts = urllib.parse.urlsplit(url)
        return parts.scheme == "http" and parts.hostname in LOOPBACK
    except ValueError:
        return False


def _https_or_loopback(url: str) -> bool:
    return _is_https(url) or _is_loopback_http(url)


class _HttpsRedirects(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, req, fp, code, msg, headers, newurl):
        if not (_is_https(newurl) or (_is_loopback_http(req.full_url) and _is_loopback_http(newurl))):
            raise urllib.error.URLError(f"refusing to follow a redirect to {newurl} (not HTTPS)")
        return super().redirect_request(req, fp, code, msg, headers, newurl)


_OPENER = urllib.request.build_opener(_HttpsRedirects)


def _open_source(source: str):
    if source.lower().startswith(("http://", "https://")):
        if not _https_or_loopback(source):
            raise Error(Code.DOWNLOAD_FAILED, f"refusing to download {source}: only HTTPS URLs are allowed")
        return _open(source)
    try:
        return Path(source).expanduser().open("rb")
    except OSError as e:
        raise Error(Code.DOWNLOAD_FAILED, f"opening package {source} failed: {e}") from e


def _open(url: str):
    try:
        return _OPENER.open(url, timeout=60)
    except urllib.error.HTTPError as e:
        # Say where a redirect went: some networks get sent to a mirror without the file (issue #18).
        where = f" (redirected to {e.url})" if e.url and e.url != url else ""
        raise Error(Code.DOWNLOAD_FAILED, f"downloading {url} failed: HTTP {e.code} {e.reason}{where}") from e
    except (urllib.error.URLError, http.client.HTTPException, ValueError, OSError) as e:
        raise Error(Code.DOWNLOAD_FAILED, f"downloading {url} failed: {e}") from e
