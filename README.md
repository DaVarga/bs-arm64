# bs-arm64: native ARM64 Beat Saber on Proton

> [!NOTE]
> The easiest way to get this running on your Frame is the Frame-compatible BSManager fork, which
> installs it with one click.
> **[How to install on the Steam Frame](https://github.com/DaVarga/bs-manager/blob/bs-arm64/docs/steam-frame.md)**

Run Beat Saber as a **native Windows ARM64** program on ARM64 Linux under Proton, tested on the
**Steam Frame**, instead of emulating the x64 build with FEX. This fork is pinned to Beat Saber 1.44.1
(Unity 6000.0.40f1, the newest version with the mods it is used with); other 6000.0.40f1 versions
(1.40.9 through 1.45.0) install too with `bs-arm64.sh`, but BSManager's ARM64 tab offers only 1.44.1.
Unity 6000.3.19f1 (1.45.1 through 1.46.0) is supported upstream; this fork leaves it out until the
mods it is used with support those versions (see [Game versions](#game-versions)).

The game's engine and C# code both run natively. Only Proton's small `steam.exe` launcher stays x64.

## Supply-chain hardening in this fork

This fork builds the same runtime as upstream. It adds checks around every input that the build
and the installer take from elsewhere. Upstream relies on reasonable defaults, such as "a commit
fetched by id from GitHub belongs to the repository in the URL", "a download URL serves the
expected file" and "the cache still holds what was downloaded". This fork replaces each of those
assumptions with a check, so that a compromised mirror, fork, account or cache can't change what
gets built or installed. It is defence in depth, not a judgement of upstream's code.

What is trusted, and why: Valve's Proton SDK image, Valve's Proton, Wine and DXVK repositories,
and what those pin (Valve ships them). Unity's files are trusted only through Unity's own
signatures. Khronos' OpenXR-SDK and BSIPA are trusted through their maintainers' release tags.
Everything else is pinned by hash or checked against one of those.

| Input | Check in this fork |
|---|---|
| Build environment | Valve's Proton SDK image, pinned by digest; `build.sh` stops when started outside it ([docs/BUILD.md](docs/BUILD.md)) |
| Proton, Wine, DXVK | Proton by commit, which must be Valve's release tag (checked online before first use); Wine and DXVK must be that commit's own submodules, since a commit fetched by id from GitHub can come from any fork of the repository |
| OpenXR-SDK, BSIPA | By commit, which must be the maintainers' release tag |
| DXVK's subprojects | Only the submodules its commit pins; Meson may not download or substitute others |
| Unity Mono sources, MonoMod.Core | SHA-256 pins, checked before a download is kept |
| Patches | Must apply without fuzz onto clean copies of the pinned sources |
| Build output | Plain ARM64 native DLLs only, the full Steam API exported, and link timestamps of 0 so that two builds of the same pins can be compared byte for byte; the release tarballs of one commit and version are byte-identical too |
| CI | Build and test jobs run with no token permissions, check out the pushed commit with plain git, use actions pinned by commit, and upload only the release tarballs they built (no Unity files). Releases are built twice and must match byte for byte, carry a build-provenance attestation, and are published only after the maintainer approves. The one job that can write to the repository runs no repository code |
| Installer downloads | HTTPS only, redirects included (plain HTTP only to this machine); package entries can't be written outside the cache |
| Unity's player and OpenXR plugin | Installed only when they match SHA-256 pins in `versions.env`. The [pin-unity](.github/workflows/pin-unity.yml) workflow derives those pins after checking Unity's Apple installer signature (pkgutil), its Authenticode signature with a pinned certificate, and the engine version. Custom sources and the cache are checked the same way |

Not covered: the game files Steam installs, mods (audit those separately), and the device's OS.
The BSManager links in this README are upstream's; this fork's releases are built from this
repository.

## Results on the Steam Frame

Beat Saber 1.44.1, the same replay (STARLIGHT, Expert+) five times on each build, 2160 × 2160 per eye
at 120 Hz, with reduced graphics settings (anti-aliasing 2×, Bloom, mirror, smoke and Screen
Distortion off):

| | Native ARM64 | x64 via FEX |
|---|---|---|
| Frame rate | ~120 fps | ~104 fps |
| Reprojected frames (SteamVR) | 1.0 % | 30.9 % |
| App CPU time per frame | 4.2 ms | 8.4 ms |
| System power | 14.4 W | 19.2 W |

With the game's default graphics settings the GPU is the limit on both builds (~39 fps each), so lower
those first.

## Tips

- Turn off **Adaptive SFX** (Solo → song selection → **Player Settings** tab). On ARM64 its loudness
  measurement takes most of the audio thread; with it off, 30 % fewer slow frames. Hit sounds then no
  longer adapt to the song's loudness.
- Turn off **Screen Distortion** in the graphics settings. It costs a lot of GPU time on the Frame.

## Foveated rendering (optional)

bs-arm64 uses SteamVR's own foveated rendering, the same one Steam turns on for the x64 game. Turn on
Beat Saber's **Properties** → **Performance** → **Foveated Rendering** in Steam; `bs-arm64.sh launch`
follows it (`--foveation` / `--no-foveation` override it). With the Frame's eye tracking, the sharp
area follows your eyes. Steam's default strength is mild; `FDM_DEBUG=enable,hi` saves more GPU time.

AssetBundleLoadingTools' **Enable Multi-Pass Rendering** turns foveated rendering off. Check it when
you copy `UserData` over from a Windows install.

## What works

| Area | Status |
|---|---|
| Menu, maps (official), audio, visuals | ✅ |
| Steam (login, ownership, platform init, online services) | ✅ |
| OpenXR on SteamVR, controllers, recenter | ✅ |
| Mods: BSIPA 4.3.7 or 4.3.8 + Harmony (tested: SiraUtil, BSML, SongCore, BS Utils) | ✅ on 1.41.1 – 1.44.1 (see [Game versions](#game-versions)) |
| Burst-compiled code | ⚠️ runs as managed code (no ARM64 Burst library) |
| LIV mixed-reality capture | ❌ not available |

## Game versions

The native runtime depends on the game's Unity engine, not on its version. The installer reads the
engine from the instance and downloads that engine's ARM64 player. Every version in the table was
tested on the Frame with Proton 11.0-2c, 11.0-2e and 11.0-3: without BSIPA to the main menu, and with
BSIPA through a whole level:

| Beat Saber | Unity | Without mods | With mods |
|---|---|---|---|
| 1.40.8 and older | 2022.3.33f1 | ❌ the installer refuses it | |
| 1.40.9 – 1.40.13 | 6000.0.40f1 | ✅ | BeatMods has no mods for these versions |
| 1.41.1 – 1.44.1 | 6000.0.40f1 | ✅ | ✅ |
| 1.44.2 – 1.45.0 | 6000.0.40f1 | ✅ | BeatMods has no mods for these versions yet; BSIPA 4.3.7 loads |
| 1.45.1 – 1.46.0 | 6000.3.19f1 | not included in this fork (supported upstream) | BeatMods has no mods for these versions yet |

In upstream's builds for 1.45.1 through 1.46.0, Unity's OpenXR plugin is one version older than the
one the game ships, because Unity stopped publishing an ARM64 build of it (see
[docs/ARCHITECTURE.md](docs/ARCHITECTURE.md#openxr)).

## How it works

The ARM64 player comes from the same Unity version the game was built with. Every native piece around
it that only existed as x64 or ARM64EC (Steam API, OpenXR, DXVK, the mod loader, ...) has an ARM64
replacement, built from source here. See [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md).

## Quick start

With a launcher: the [BSManager fork](https://github.com/DaVarga/bs-manager)'s **ARM64 tab** installs
the release matching your Proton version (see the note at the top).

By hand, on the device, with **Proton 11.0 (ARM64)** installed from Steam (Library → Tools): download
the release tarball for your Proton version from the
[releases page](https://github.com/DaVarga/bs-arm64/releases), then:

```sh
tar xf bs-arm64-*.tar.gz && cd bs-arm64-*/
./bs-arm64.sh install <instance>   # also downloads Unity's ARM64 player
./bs-arm64.sh launch  <instance>
./bs-arm64.sh uninstall <instance> # restores the x64 files
```

`<instance>` is the folder of a Beat Saber install (e.g. a BSManager instance); work on a copy. For a
bug report, paste the output of `./bs-arm64.sh doctor <instance>`. To build it yourself, see
[docs/BUILD.md](docs/BUILD.md).

## Docs

- [docs/INSTALL.md](docs/INSTALL.md): the installer, what it changes, launching, troubleshooting
- [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md): every component, and why it's needed
- [docs/BUILD.md](docs/BUILD.md): building and releasing
- [docs/UPSTREAM.md](docs/UPSTREAM.md): bugs in other projects we work around
- [docs/LEGAL.md](docs/LEGAL.md): licenses, and what may or may not be redistributed
- [Supply-chain hardening](#supply-chain-hardening-in-this-fork): what this fork checks, and why

## License

MIT (see [LICENSE](LICENSE)) for the original code. The patches follow their upstream licenses. This
project is unofficial and not affiliated with Beat Games, Valve or Unity. See
[docs/LEGAL.md](docs/LEGAL.md).
