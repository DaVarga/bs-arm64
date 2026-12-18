"""The parts we may not redistribute, downloaded from Unity's servers into the cache:
the Windows ARM64 player of the game's Unity version, and Unity's OpenXR plugin (ARM64)."""
import http.client
import shutil
import struct
import tarfile
import urllib.error
import urllib.parse
import urllib.request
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
    """Fetch an engine's missing files; optionally read each package from a local path or HTTPS URL."""
    cache.mkdir(parents=True, exist_ok=True)
    player = cache / f"unity-{engine.version}"
    if not (player / PLAYER_VARIATION / "UnityPlayer.dll").is_file():
        out.log(f"Unity {engine.version} Windows ARM64 player (streams the ~500 MB package, keeps ~40 MB)")
        source = unity_src or player_url(engine)
        tmp = player.with_name(player.name + ".tmp")
        shutil.rmtree(tmp, ignore_errors=True)
        with _open_source(source) as response:
            try:
                unity_pkg.extract(response, tmp, [f"{PLAYER_VARIATION}/{f}" for f in PLAYER_FILES], out.progress)
            except (ValueError, EOFError, OSError, struct.error) as e:
                raise Error(Code.DOWNLOAD_FAILED, f"reading {source} failed: {e}") from e
        missing = [f for f in PLAYER_FILES if not (tmp / PLAYER_VARIATION / f).is_file()]
        if missing:
            raise Error(Code.DOWNLOAD_FAILED, f"{source} has no {', '.join(missing)}")
        tmp.rename(player)

    openxr = cache / f"unity-openxr-{engine.openxr_version}" / "UnityOpenXR.dll"
    if not openxr.is_file():
        out.log(f"Unity OpenXR {engine.openxr_version} ARM64 plugin")
        source = openxr_src or openxr_url(engine)
        uwp_dll = None
        with _open_source(source) as response:
            try:
                with tarfile.open(fileobj=response, mode="r|gz") as tgz:
                    for member in tgz:
                        member_file = tgz.extractfile(member) if member.name == OPENXR_MEMBER else None
                        if member_file:
                            with member_file:
                                uwp_dll = member_file.read()
                            break
            except (tarfile.TarError, EOFError, OSError) as e:
                raise Error(Code.DOWNLOAD_FAILED, f"reading {source} failed: {e}") from e
        if uwp_dll is None:
            raise Error(Code.DOWNLOAD_FAILED, f"{source} has no {OPENXR_MEMBER}")
        try:
            patched = openxr_patch.patch(uwp_dll)
        except (ValueError, struct.error) as e:
            raise Error(Code.DOWNLOAD_FAILED, f"patching UnityOpenXR.dll from {source} failed: {e}") from e
        openxr.parent.mkdir(parents=True, exist_ok=True)
        openxr.with_suffix(".tmp").write_bytes(patched)
        openxr.with_suffix(".tmp").rename(openxr)

    out.log(f"fetched into {cache}")
    return Fetched(player=player / PLAYER_VARIATION, openxr=openxr)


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
