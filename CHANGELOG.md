# Changelog

All notable changes to bs-arm64. Each release lists the Proton versions it was tested with (see its
release notes).

This supply-chain-hardened fork's releases are upstream's version plus a fork revision (e.g.
0.5.2.1). Entries up to 0.5.2 are upstream's releases (DaVarga/bs-arm64) and link there.

## [0.5.2.1] – 2026-12-21

Tested on the Steam Frame with Proton 11.0-3 (the `proton-11.0-3` build): the game starts, first-time
setup works, a song plays and recentring works, without mods. These DLLs are byte-identical to the
ones tested. Mods and the 11.0-2c/2e build haven't been tested on the Frame in this fork yet.

### Added
- A release workflow (`release.yml`). Pushing a new CHANGELOG version to master builds every pin
  set twice and requires byte-identical files. It attests the tarballs and the manifest (build
  provenance) and publishes the release only after the maintainer approves. Pushes to `hardening`
  run the same steps as a dry run. Versions are upstream's plus this fork's revision, e.g.
  `0.5.2.1`. Check a release with `gh attestation verify` (docs/BUILD.md).

### Changed
- The release notes, README and docs point at this fork's releases and say how to check them. The
  release notes no longer recommend upstream's BSManager ARM64 tab, which installs upstream's
  releases. A hand build's `SOURCES.md` defaults to this fork's repository, and `package` refuses
  a `BS_ARM64_REPO_URL` that isn't `https://github.com/<owner>/<repo>`.
- This fork supports Unity 6000.0.40f1 only and is pinned to Beat Saber 1.44.1 (`BS_VERSIONS`), the
  newest version with the mods it is used with. `install` and `fetch` refuse 1.45.1 through 1.46.0
  (Unity 6000.3.19f1) with `UNSUPPORTED_ENGINE`; `uninstall` still works on them. A launcher reading
  this fork's manifest offers only 1.44.1; other 6000.0.40f1 versions install with `bs-arm64.sh`.
- The native DLLs are linked without a link time (their PE timestamps are 0), so two builds of the
  same pins can be compared byte for byte. `./sdk-build.sh package` refuses a DLL with a non-zero
  link timestamp. The release tarballs of one commit and version are byte-identical too: file
  times are the commit time, permissions are normalised and gzip stores no timestamp.
- Building needs Valve's Proton SDK image (pinned by digest, `./sdk-build.sh`); `build.sh` refuses
  to run outside it. The toolchain is the image's llvm-mingw instead of a downloaded prebuilt one,
  and `MonoPosixHelper.dll` is built with the zlib bundled in Valve's Wine (`licenses/` and
  `SOURCES.md` change accordingly).

### Security
- Every source and package the build fetches is pinned by commit or SHA-256 and checked before
  use. Proton must be Valve's release tag, Wine and DXVK must be that commit's own submodules,
  OpenXR-SDK and BSIPA must be their maintainers' release tags, DXVK builds only from its pinned
  subprojects, and a patch that doesn't apply stops the build. See the README's "Supply-chain
  hardening in this fork".
- `fetch`/`install` accept only Unity's own files: the Unity package, the OpenXR package, the
  player files and the OpenXR DLL taken from them must match SHA-256 pins in `versions.env`, which
  the `pin-unity` workflow derives from Unity's signed packages. That covers custom
  `--unity-src`/`--openxr-src` sources and mirrors too. A cached file that no longer matches is
  fetched again instead of installed. A package that doesn't match fails with `DOWNLOAD_FAILED`.
- `fetch`/`install` refuse a Unity package entry that would be written outside the cache (an
  absolute path, `..`, or a symlinked folder), instead of writing it there.
- Downloads are HTTPS only, and so are their redirects. Plain HTTP works only to a server on this
  machine, and a redirect may only go there from a download that started there. A custom
  `--unity-src`/`--openxr-src` URL or a mirror redirect that uses plain HTTP now fails with
  `DOWNLOAD_FAILED`.

## [0.5.2] – 2026-12-13

### Added
- Mods with BSIPA 4.3.8 ([#28](https://github.com/DaVarga/bs-arm64/issues/28)). BSIPA 4.3.8 ships
  MonoMod.Core 1.3.5, which already has the Windows ARM64 ABI, so `install` keeps it and only swaps
  in the ARM64 Doorstop. `bs-arm64-manifest.json` lists 4.3.8 (`BSIPA_VERSIONS`), so BSManager
  offers mod support for it. BSIPA 4.3.7 works as before. Tested on the Frame with Beat Saber 1.44.1
  and Proton 11.0-3.

## [0.5.1] – 2026-12-01

### Added
- `doctor <instance>` lists the installed mods with their versions, read from the BSIPA plugins in
  the instance's `Plugins` folder.

### Fixed
- Foveated rendering lost its sharp centre with mods that add an image effect to the main camera,
  such as Camera2 ([#16](https://github.com/DaVarga/bs-arm64/issues/16)). The game then
  renders the eyes into an intermediate texture and copies each eye into the headset's image in a
  pass of its own. SteamOS' foveation layer put its density map on those copies as well, and the
  copies came out at reduced resolution everywhere, gaze point included. DXVK now asks the layer to
  leave single-eye passes alone (`patches/dxvk/0007-fdm-skip-per-eye-copies.patch`); the eye pass
  itself is foveated as before. Without such mods nothing changes.

## [0.5.0] – 2026-11-30

Tested on the Frame with Proton 11.0-2c, 11.0-2e and 11.0-3: every Beat Saber version 1.40.9 through
1.46.0, without BSIPA to the main menu and with BSIPA through a whole level.

### Added
- Works with Proton 11.0-3 ([#26](https://github.com/DaVarga/bs-arm64/issues/26)). Proton 11.0-3
  regenerated wineopenxr and changed lsteamclient, so the release has a second tarball,
  `bs-arm64-<version>-proton-11.0-3.tar.gz`, built against 11.0-3's Proton, Wine and DXVK
  (`proton/proton-11.0-3.env`). Proton 11.0-2c and 11.0-2e keep the `proton-11.0-2c` tarball.
  `bs-arm64-manifest.json` points each Proton version at its tarball, so BSManager picks the right
  one; each tarball's installer accepts only its own Proton versions.
- Beat Saber 1.44.2, 1.44.3 and 1.45.0 (Unity 6000.0.40f1). The engine was supported already; BSManager
  now offers these versions too (`BS_VERSIONS`).
- Beat Saber 1.45.1 through 1.46.0 (Unity 6000.3.19f1). The built DLLs don't depend on the Unity engine,
  so one release now covers both engines: `versions.env` lists them (`UNITY_VERSIONS`) with each
  one's player changeset and OpenXR package version, and `install` picks the set for the instance's
  engine. Versions on Unity 6000.0.40f1 install exactly what they did before.
- On Unity 6000.3.19f1 the OpenXR plugin is com.unity.xr.openxr 1.16.1, not the 1.17.1 the game
  ships: Unity publishes no ARM64 build after 1.16.1 (see `docs/ARCHITECTURE.md`, OpenXR).

- `install` records the release that installed an instance in `.bs-arm64/release`, and
  `status --json` reports it as `installedRelease`.

### Fixed
- Beat Saber 1.44.2 and later (URP) ran a level at 60 Hz instead of 120 Hz with anti-aliasing on.
  The menu sometimes renders the scene in two passes; DXVK took the second pass's load for a read
  of discarded data and stored the multisampled color and depth every frame from then on (about
  5 ms of GPU time). DXVK now sees that the first pass stored the target
  (`patches/dxvk/0006-msaa-store-makes-target-valid.patch`): 10.2 ms to 6.4 ms GPU time on 1.44.2,
  11.5 ms to 6.6 ms on 1.46.0. Older versions are unchanged (4.7 ms on 1.44.1).

### Changed
- `fetch <instance>` fetches for the instance's engine; `fetch` without one fetches for every
  supported engine. `fetch --unity-src` / `--openxr-src` now need the instance, since a package is
  for one engine.
- The `UNSUPPORTED_ENGINE` message names the supported engines:
  `...; this release supports Unity 6000.0.40f1, 6000.3.19f1`.

## [0.4.1] – 2026-10-29

### Added
- `fetch` and `install` accept `--unity-src PATH_OR_URL` and `--openxr-src PATH_OR_URL` to use local
  Unity Windows Mono support and OpenXR packages or custom HTTP(S) URLs when Unity's default
  downloads are inaccessible ([#18](https://github.com/DaVarga/bs-arm64/issues/18)). Providing both
  packages locally also allows installation without downloads.

## [0.4.0] – 2026-10-20

### Changed
- The installer is now a Python package (`install/bs_arm64`, standard library only); `bs-arm64.sh`
  only starts it. Same commands, options, output and install record, so released BSManager versions
  keep working with it.
- `launch` starts the game under Steam's `reaper`, as Steam does. Without it, Steam treats the game as
  a non-VR app: the Frame's non-VR frame limiter capped it (e.g. 40 FPS at 120 Hz) and its desktop
  window showed in the VR overlay ([#14](https://github.com/DaVarga/bs-arm64/issues/14)).
  Launchers that start Proton themselves, like released BSManager versions, don't get this fix.
- `launch` follows Beat Saber's Foveated Rendering switch in Steam; `--foveation` / `--no-foveation`
  override it. It runs in the foreground now (arguments after `--` go to the game); `--detach` starts
  it in the background as before.
- With foveated rendering off, `launch` no longer sets `DISABLE_VULKAN_FDM_INJECTION_LAYER=1`. The
  startup hang it worked around came from Valve's layer being listed twice in `XDG_DATA_DIRS` (e.g. by
  an AppImage), not from the layer itself; without the variables the layer stays inactive.
- `install` creates the Wine prefix with Proton if it doesn't exist, so the game no longer has to be
  launched once before installing.
- A failed download names the URL and where it was redirected
  ([#18](https://github.com/DaVarga/bs-arm64/issues/18)).

### Removed
- Cleanup of files from old releases on reinstall: the eye-tracking layer (0.2.0 and older), Microsoft's
  `vcruntime140_1.dll` and `lsteamclient_a64.dll` in the game folder. An instance installed with one of
  those releases keeps these unused files; uninstall still restores the original files.

### Added
- `doctor [<instance>]`: versions and state, for a bug report.
- `status <instance>` and `--json` on every command, for launchers (docs/INSTALL.md, "For launchers").

## [0.3.2] – 2026-10-10

### Changed
- Works with Proton 11.0-2e as well as 11.0-2c ([#11](https://github.com/DaVarga/bs-arm64/issues/11)).
  2e changes nothing the DLLs depend on, so this is the same build, tested with 2e on the Steam
  Frame. `PROTON_TAGS` in `versions.env` lists the tested Proton versions and the installer accepts
  only those. On 2e, BSManager needs the version that reads `protonVersions` (after 1.6.0-frame.5)
  to install it. After Steam updates Proton, run install again (or reinstall in BSManager's ARM64
  tab).
- `bs-arm64-manifest.json` has a new `protonVersions` field: the Proton versions the release works
  with, and for each the release asset to install. `proton` stays for older BSManager versions and
  still names the Proton version the DLLs are built against.

## [0.3.1] – 2026-10-08

### Fixed
- Wrong environment objects on the Steam Frame, e.g. in the Grid ("Cube") environment
  ([#8](https://github.com/DaVarga/bs-arm64/issues/8)). Wine on ARM64 writes the floating-point status
  into the control register after each window callback
  ([bug 60453](https://bugs.winehq.org/show_bug.cgi?id=60453)). On the Frame's CPU that makes
  denormal floats read as zero, and Unity's `Mathf.Approximately(0, 0)` returns false.
  `steam_api64.dll` now patches that instruction in the game's copy of Wine's `ntdll.so` when it
  loads; `STEAMAPI_ARM64_FPCR_FIX=0` turns it off. Proton's files are not changed.

## [0.3.0] – 2026-10-04

### Added
- Beat Saber 1.40.9 through 1.44.0, besides 1.44.1: every version on Unity 6000.0.40f1. Mods work on
  1.41.1 and later; BeatMods has no mods for 1.40.9–1.40.13.
- `steam_api64.dll` also serves games built against older Steamworks SDKs (1.40.x uses SDK 1.57): it
  exports their entry points (`SteamAPI_Init`, …), hands out its own interface versions when a game
  asks for older ones, and passes the functions newer SDKs dropped to Steam's old interfaces.
- `bs-arm64-manifest.json` on each release: the Unity engines, Beat Saber versions and BSIPA versions
  it was tested with, for BSManager.
- `STEAMAPI_ARM64_LOG=<file>` writes the Steam log to a file; a build with
  `STEAM_API_CFLAGS=-DSHIM_TRACE_CALLS` logs every Steam call.

### Changed
- The installer checks the instance's Unity engine instead of its game version
  ([#4](https://github.com/DaVarga/bs-arm64/pull/4), thanks @Felixoid) and refuses other engines
  (e.g. 1.40.8, Unity 2022.3.33f1) before changing anything.

### Docs
- README: the supported game versions and what was tested on each.

## [0.2.2] – 2026-10-04

### Changed
- The C++ runtime next to the game is now Wine's own, built from the matching Proton source with
  Wine's fix for the ARM64 exception-handling crash ([bug 60399](https://bugs.winehq.org/show_bug.cgi?id=60399),
  merged upstream as [6964eb2](https://github.com/wine-mirror/wine/commit/6964eb2b018a9029b561124269e7ceec5bde8086))
  backported. It installs `ucrtbs64.dll`, `vcruntime140.dll` and `msvcp140.dll` only in the ARM64
  instance; the prefix, other games and BSManager's launch settings are unchanged.
- Mods use the unmodified upstream MonoMod.Core 1.3.4, which has the Windows ARM64 ABI, instead of
  our patched rebuild of 1.3.3. The installer upgrades BSIPA's 1.3.3 and earlier bs-arm64 builds.
- Reinstalling over an earlier release swaps the runtimes and keeps the original backups; uninstall
  restores them. The `vcruntime140_1.dll` earlier releases installed is removed.
- The installer checks the Wine prefix and Proton before changing the instance, so a missing prefix
  no longer leaves it half installed.

### Removed
- The Microsoft VC++ ARM64 runtime download (`fetch` no longer needs it) and `vcredist_extract.py`.
- The local MonoMod patch; building no longer needs a .NET SDK.
- The Wine C++ exception-handling reproducer (`tools/repro/cxx-eh`); it is attached to the Wine bug.

### Docs
- [UPSTREAM.md](docs/UPSTREAM.md): the Wine and MonoMod bugs are fixed upstream; what we carry until
  Proton and BSIPA pick the fixes up.

## [0.2.1] – 2026-09-30

### Changed
- Foveated rendering now uses SteamVR's own (Valve's `fdm_injection` layer), the same one Steam turns
  on for the x64 game, instead of our DXVK implementation. It follows the eyes too and is cheaper:
  GPU 2.92 vs 3.16 ms and CPU 4.70 vs 5.37 ms per frame compared to 0.2.0's (STARLIGHT, 1776 px per
  eye, no MSAA). Steam's Foveated Rendering switch turns it on through BSManager v1.6.0-frame.4 or
  later; by hand, `bs-arm64.sh launch --foveation`. `FDM_DEBUG=enable,med` or `enable,hi` foveates
  more than Steam's mild default.
- The installer removes 0.2.0's eye-tracking OpenXR layer from the Wine prefix.

### Removed
- Our own fixed and eye-tracked foveated rendering (`BS_ARM64_FDM`, `BS_ARM64_FDM_*`) and
  `XrApiLayer_bs_arm64_gaze.dll`.

### Docs
- What trips up a first install on a fresh Frame, and a list of upstream bugs we work around
  ([UPSTREAM.md](docs/UPSTREAM.md)), including why Valve's layer hangs games started outside Steam.
- AssetBundleLoadingTools' multi-pass mode draws everything twice; check it when copying `UserData`
  from Windows.

## [0.2.0] – 2026-09-27

### Added
- Eye-tracked foveated rendering: the sharp area follows your eyes using SteamVR's eye tracking.
  Turn it on in Steam (Beat Saber → ⚙ → Properties → Performance → Foveated Rendering); BSManager reads
  that switch when it starts the game. With a manual install, start the game with `BS_ARM64_FDM=1`. A new OpenXR layer (`XrApiLayer_bs_arm64_gaze.dll`,
  registered by the installer, loaded only when foveated rendering is on) reads the gaze, and DXVK
  gives each eye its own density map around it. Without eye tracking the fixed profile applies.
  GPU time 4.2 → 3.6 ms per frame and system power 15.6 → 14.3 W compared to the fixed profile
  (4.8 ms / 16.7 W without foveated rendering; 2160, 120 Hz).
- `BS_ARM64_FDM_GAZE_*` variables for the sharp radius and the gaze correction, plus a debug
  crosshair (`BS_ARM64_FDM_GAZE_CROSSHAIR=1`), see [ARCHITECTURE.md](docs/ARCHITECTURE.md#graphics-dxvk).

## [0.1.7] – 2026-09-27

### Fixed
- Frozen ghost images of the menu and sabers with **Screen Distortion** on (since 0.1.6). For the
  effect the game keeps drawing on its multisampled scene after resolving it, which the 0.1.6
  optimization had already discarded. DXVK now stores such a target again once a later pass loads it;
  without Screen Distortion the saving stays.

### Added
- Optional fixed foveated rendering for the Frame's GPU: start the game with `BS_ARM64_FDM=1` and DXVK
  renders the edges of each eye at lower resolution. GPU time 4.8 → 4.2 ms per frame, system power
  16.7 → 15.4 W (2160, 120 Hz, MSAA on). Radius and densities are set with `BS_ARM64_FDM_*`
  variables, see [ARCHITECTURE.md](docs/ARCHITECTURE.md#graphics-dxvk). Off by default.

### Changed
- README: turn off Screen Distortion (expensive on the Frame's GPU), and where the Adaptive SFX
  setting is (Solo → song selection → Player Settings tab).

## [0.1.6] – 2026-09-27

### Changed
- DXVK doesn't store multisampled render targets after resolving them inside the render pass. Beat
  Saber resolves its 2× MSAA scene that way, so on the Frame's tiled GPU this saves writing about
  150 MB per frame: GPU time 6.3 → 4.8 ms per frame, system power 17.6 → 16.7 W (2160, 120 Hz).
  Anti-aliasing is unchanged. `BS_ARM64_KEEP_MSAA=1` restores DXVK's behavior.

## [0.1.5] – 2026-09-27

### Fixed
- Install right after installing BSIPA failed with "still running": the installer now waits up to
  30 s for Wine's helper processes to exit, and names the programs still running if they don't.

## [0.1.4] – 2026-09-27

### Added
- ARM64 `LIV_Bridge.dll` stub. The game's LIV SDK (mixed reality capture) only ships an x64 bridge,
  so every frame threw `DllNotFoundException` and BSIPA logged it. About 0.6 ms less CPU per frame and
  steadier frame times. LIV capture itself is still not available.
- Tip in the README: turn off **Adaptive SFX** in the player settings; its loudness measurement is
  expensive on ARM64.

### Fixed
- Install and uninstall stop with a message instead of hanging when the Wine prefix is in use (game
  still running, or a Wine process left over from an earlier launch).

## [0.1.3] – 2026-09-26

### Fixed
- A version freshly downloaded in BSManager was rejected as "Beat Saber unknown": the installer now
  reads the game version from `globalgamemanagers`, as BSManager does, instead of
  `BeatSaberVersion.txt`, which only exists after BSIPA ran.

### Changed
- README links the Steam Frame install guide at the top.

## [0.1.2] – 2026-09-26

### Changed
- README, INSTALL.md and the release notes point to the Steam Frame BSManager fork, whose ARM64 tab
  runs this installer.
- The installer prints its "start with" hint only when run from a terminal.

### Fixed
- Uninstall no longer brings BSIPA's Doorstop back if BSIPA was removed in between.

## [0.1.1] – 2026-09-26

### Added
- `install --no-mods`: install only the ARM64 engine and leave BSIPA's files alone.
- `launch --no-mods`: start once without mods.

## [0.1.0] – 2026-09-26

First release: Beat Saber 1.44.1 as a native Windows ARM64 program on Proton 11.0 (ARM64), with
Steam, OpenXR on SteamVR and BSIPA mods.

- Unity's Windows ARM64 player, downloaded by the installer together with Unity's OpenXR plugin and
  Microsoft's ARM64 VC++ runtime.
- `steam_api64.dll`: Steamworks flat API on top of Proton's lsteamclient, built for ARM64.
- `lsteamclient_a64.dll`, `wineopenxr_a64.dll`: Proton's Windows halves, built for pure ARM64.
- Patched Khronos OpenXR loader, import-patched UnityOpenXR.
- DXVK and `MonoPosixHelper.dll` for ARM64.
- Mods: BSIPA's Doorstop (`winhttp.dll`) for ARM64, and MonoMod.Core with a Windows ARM64 ABI so
  Harmony can patch.
- Release packaging and GitHub workflow; the installer refuses other Proton builds.

[0.5.2.1]: https://github.com/KShizuko/bs-arm64/releases/tag/v0.5.2.1
[0.5.2]: https://github.com/DaVarga/bs-arm64/releases/tag/v0.5.2
[0.5.1]: https://github.com/DaVarga/bs-arm64/releases/tag/v0.5.1
[0.5.0]: https://github.com/DaVarga/bs-arm64/releases/tag/v0.5.0
[0.4.1]: https://github.com/DaVarga/bs-arm64/releases/tag/v0.4.1
[0.4.0]: https://github.com/DaVarga/bs-arm64/releases/tag/v0.4.0
[0.3.2]: https://github.com/DaVarga/bs-arm64/releases/tag/v0.3.2
[0.3.1]: https://github.com/DaVarga/bs-arm64/releases/tag/v0.3.1
[0.3.0]: https://github.com/DaVarga/bs-arm64/releases/tag/v0.3.0
[0.2.2]: https://github.com/DaVarga/bs-arm64/releases/tag/v0.2.2
[0.2.1]: https://github.com/DaVarga/bs-arm64/releases/tag/v0.2.1
[0.2.0]: https://github.com/DaVarga/bs-arm64/releases/tag/v0.2.0
[0.1.7]: https://github.com/DaVarga/bs-arm64/releases/tag/v0.1.7
[0.1.6]: https://github.com/DaVarga/bs-arm64/releases/tag/v0.1.6
[0.1.5]: https://github.com/DaVarga/bs-arm64/releases/tag/v0.1.5
[0.1.4]: https://github.com/DaVarga/bs-arm64/releases/tag/v0.1.4
[0.1.3]: https://github.com/DaVarga/bs-arm64/releases/tag/v0.1.3
[0.1.2]: https://github.com/DaVarga/bs-arm64/releases/tag/v0.1.2
[0.1.1]: https://github.com/DaVarga/bs-arm64/releases/tag/v0.1.1
[0.1.0]: https://github.com/DaVarga/bs-arm64/releases/tag/v0.1.0
