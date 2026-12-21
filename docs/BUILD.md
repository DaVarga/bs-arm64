# Building

`build.sh` builds the native components from pinned sources ([versions.env](../versions.env)) into
`out/` and downloads the pinned upstream MonoMod.Core package. Native output is Windows ARM64
(`aarch64-w64-mingw32`); MonoMod.Core is managed code.

## Requirements

An aarch64 Linux host with rootful Docker (your user in the `docker` group, not `sudo`), e.g. GitHub's
`ubuntu-24.04-arm` runners, and a regular clone (not a git worktree). `build.sh` runs inside
Valve's Proton SDK image, the one Valve builds Proton ARM64 in, pinned by digest as
`PROTONSDK_IMAGE` in each pin set. The image provides every build tool and the toolchain
(llvm-mingw at `/opt/llvm-mingw`); nothing is installed on the host. `./sdk-build.sh` pulls the
pinned image and runs `build.sh` in it; `build.sh` refuses to run anywhere else. When a pin set's
image changes, its next build first deletes that pin set's `obj*/`, `out*/` and `wine-tools`, so
nothing built with another toolchain is reused.

The image name for a Proton version is `STEAMRT_IMAGE` for `TARGET_ARCH=arm64` in that Proton tag's
`Makefile.in`. The `inspect-sdk-image` workflow checks that the pinned images have what `build.sh`
needs; add a new image to its matrix by tag to get its digest and check it before pinning it.

The `monomod` step extracts the unmodified `net452` DLL from MonoMod.Core 1.3.4's official NuGet
package after checking its pinned SHA-256. It requires no .NET SDK or local MonoMod patch.

## Steps

```sh
./sdk-build.sh                 # everything
./sdk-build.sh steam-api dxvk  # selected steps
./sdk-build.sh all package     # everything, then the release tarball
```

| Step | What it does |
|---|---|
| `fetch` | fetch Proton (`PROTON_COMMIT`, which Valve's `PROTON_TAG` must point to; checked online until it has passed), Wine and DXVK (which must be that Proton commit's submodule commits; DXVK with its submodules), OpenXR-SDK and BSIPA (`OPENXR_SDK_COMMIT`, `BSIPA_COMMIT`, which their upstream release tags must point to); download Unity Mono's `zlib-helper.c` and LICENSE (SHA-256 pinned) |
| `wine-tools` | `autoreconf`, `make_specfiles`, `make_makefiles`, `make_vulkan`, then a tools-only `configure` and build of `widl`, `winebuild`, and every IDL-generated header |
| `wine-runtime` | isolated copy of Proton's pinned Wine source + `patches/wine`: build `ucrtbs64.dll`, `vcruntime140.dll`, `msvcp140.dll` as ordinary, game-local ARM64 DLLs |
| `lsteamclient` | Proton `lsteamclient/*.c` (Windows half) → `lsteamclient_a64.dll`, exports from its `.spec`, Wine builtin marker |
| `wineopenxr` | Proton `wineopenxr/{openxr_loader,loader_thunks}.c` → `wineopenxr_a64.dll`, import libs for `winevulkan`/`ntdll` generated with `winebuild --def` |
| `steam-api` | `gen.py` (flat API wrappers) + `gen_sdk_inline.py` + core/helpers → `steam_api64.dll` |
| `openxr-loader` | apply patch, CMake + Ninja → `openxr_loader.dll` |
| `dxvk` | apply patches, Meson cross build → `dxgi.dll`, `d3d11.dll` |
| `monoposixhelper` | `zlib-helper.c` + the zlib bundled in Valve's Wine (`libs/zlib`) → `MonoPosixHelper.dll` |
| `doorstop` | BSIPA's Doorstop + generated ARM64 winhttp stubs → `winhttp.dll` |
| `monomod` | download and verify the pinned upstream MonoMod.Core 1.3.4 NuGet package → unmodified `MonoMod.Core.dll` (net452) |
| `liv-bridge` | `src/liv-bridge/liv_bridge.c` → `LIV_Bridge.dll` (stub for the game's LIV SDK) |
| `package` | not part of the default run: release tarball in `dist/` (see below) |

A full build from scratch takes about 15–20 minutes, mostly Wine's header generation and DXVK.

The private runtime is built from source with its own UCRT name, including the C++ library's dynamic
lookups. Wine's build rules omit the builtin marker for these three DLLs, so they load from the game
folder without runtime registry overrides. `src/wine-runtime/verify.py` checks their architecture,
imports and exception-handler forwarders during the build and packaging. No binary name rewriting
is used. The runtime build uses `--enable-archs=aarch64` on either Linux host architecture.

## Releases

A release has **one build** of the DLLs per pin set. Each build is built against one Proton version
(`PROTON_TAG`) and works with one or more Proton versions (`PROTON_TAGS`). Only versions tested on
the Steam Frame go into `PROTON_TAGS`. The default pin set is `versions.env`; each
`proton/<tag>.env` is another one, whose lines replace those of `versions.env`
(see [Keeping in sync with Proton](#keeping-in-sync-with-proton)):

```sh
./sdk-build.sh && ./sdk-build.sh package                                      # versions.env
BS_ARM64_PROTON=proton-11.0-3 ./sdk-build.sh && BS_ARM64_PROTON=proton-11.0-3 ./sdk-build.sh package
```

A `BS_ARM64_PROTON` build has its own Proton, Wine and DXVK trees and output
(`deps/<tag>/`, `obj-<tag>/`, `out-<tag>/`) and builds in its own Proton version's SDK image; the
other sources are shared.

`./sdk-build.sh package` checks that every DLL is pure ARM64 with zero link timestamps (and
`steam_api64.dll` below 350 KB), then writes `dist/bs-arm64-<version>-<PROTON_TAG>.tar.gz` plus
its `.sha256`, and writes `dist/bs-arm64-manifest.json` from every pin set (`versions.env` and
`proton/*.env`), pointing each pin set's `PROTON_TAGS` at its tarball. So the manifest also names
tarballs you have not packaged yet: package every pin set before a release. A Proton version can
only be in one pin set.
`PROTON_TAGS` must include `PROTON_TAG`. The tarball's `versions.env` holds that build's pins, so
its installer accepts only the Proton versions it serves. BSManager 1.6.0-frame.5 and older don't read
`protonVersions`; they only find a tarball named after the user's own Proton version. The tarball holds the DLLs,
the installer (`bs-arm64.sh`, `bs_arm64/`, `VERSION`) with `versions.env`, the docs, `SHA256SUMS`, the upstream licenses in
`licenses/`, and `SOURCES.md`, which names the exact upstream sources (the LGPL source offer). The
version is `$BS_ARM64_VERSION`, or else `git describe --tags`.

The manifest lists what the release was tested with, from `versions.env`: the Proton versions
(`PROTON_TAGS`), the Unity engines (`UNITY_VERSIONS`), the Beat Saber versions (`BS_VERSIONS`) and the
BSIPA versions (`BSIPA_VERSIONS`). BSManager offers the ARM64 tab only for those Beat Saber versions,
and mod support only for those BSIPA versions:

```json
{
  "version": "v0.3.2",
  "proton": "proton-11.0-2c",
  "protonVersions": {
    "proton-11.0-2c": {"artifact": "bs-arm64-v0.3.2-proton-11.0-2c.tar.gz"},
    "proton-11.0-2e": {"artifact": "bs-arm64-v0.3.2-proton-11.0-2c.tar.gz"},
    "proton-11.0-3": {"artifact": "bs-arm64-v0.3.2-proton-11.0-3.tar.gz"}
  },
  "unityVersions": ["6000.0.40f1"],
  "bsVersions": ["1.40.9", "1.40.10", "…", "1.44.1"],
  "bsipaVersions": ["4.3.7", "4.3.8"]
}
```

| Field | Meaning |
|---|---|
| `proton` | The Proton version the default build (`versions.env`) is built against (`PROTON_TAG`). Kept for older BSManager versions. |
| `protonVersions` | The Proton versions the release works with (`PROTON_TAGS` of every pin set, each tested on the Steam Frame), and for each the release asset to install (`artifact`). Read by BSManager after 1.6.0-frame.5 to pick the tarball. |
| `unityVersions`, `bsVersions`, `bsipaVersions` | The tested Unity engines, Beat Saber and BSIPA versions. |

The manifest is attested along with the tarballs, so it is never replaced on a published release.
A Beat Saber, BSIPA or Proton version tested after a release ships as a new fork revision. A new
Proton version needs a new build anyway, because the installer checks `PROTON_TAGS` in the
tarball's own `versions.env`.

### Release workflow

[release.yml](../.github/workflows/release.yml) builds releases; nobody builds them by hand.
Versions are upstream's version plus this fork's revision: `0.5.2.1`, `0.5.2.2`, … and `0.5.3.1`
after syncing upstream 0.5.3. The first heading of `CHANGELOG.md` decides what a run does:

| Pushed branch | First CHANGELOG heading | Result |
|---|---|---|
| `master` | `## [0.5.2.1] – 2026-12-30`, not yet tagged | Release `v0.5.2.1` after the maintainer approves |
| `master` | `## Unreleased`, or a version already tagged | Nothing (no build) |
| `hardening` | any | Dry run: everything but publishing; the run summary shows what would be published |
| `release-test` | an untagged version | Draft release, to test publishing (delete it afterwards) |

Every push to these branches starts a run; there is no path filter. A run first runs the syntax checks
and installer tests, then builds each pin set twice, in two fresh clones at the same path. It stops
if any release file differs between the two builds. It then attests the tarballs and the manifest
(build provenance, signed through Sigstore). Only the `publish` job can write to the repository. It
runs in the `release` environment and waits for approval. It runs no repository code (only the
artifact download, `git ls-remote`, `jq` and `gh`) and creates the tag on the commit that was
built. Both `plan` and `publish` refuse a release in these cases:

- the version isn't newer than the newest release, since BSManager installs `releases/latest`;
- the `release` environment is missing, has no required reviewer or no branch limit. GitHub would
  create a missing environment without protection and publish without waiting. Plan also refuses
  "Prevent self-review", which would leave the run waiting for an approval that can never come.

Attestation happens before approval, so a rejected or failed master run is attested too. A version
that was rejected is never reused: fix the problem and release the next revision.

To release:

1. On `hardening`, rename `## Unreleased` to `## [x.y.z.n] – YYYY-MM-DD` and push. The dry run
   shows `master would release vx.y.z.n` and the files.
2. Fast-forward master: `git push origin hardening:master`. Don't squash or rebase-merge, so that
   master's commit is the one the dry run built.
3. Approve the `publish` job in the Actions tab.

One-time repository settings (Settings → Environments, Rules):

- Environment `release`: you as required reviewer, and deployment branches limited to `master`.
  Leave "Prevent self-review" off: you push and approve, so you could never approve your own run.
  For the draft test, add `release-test` and push a commit whose first CHANGELOG heading is an
  untagged version newer than the newest release (e.g. the release commit, before it goes to
  master): `git push origin hardening:release-test`. Approve, check the draft, then delete the
  draft and the branch, and remove `release-test` from the environment again.
- A branch ruleset for `master`: no force pushes, no deletion. Don't require pull requests: that
  would block the fast-forward push.
- A tag ruleset for `v*`: no updates and no deletion. Creation must stay allowed, because the
  `publish` job creates the tag.
- GitHub's immutable releases setting, if the repository offers it: published assets and their tags
  can then no longer change.
- Approve within 30 days: the attested files are kept that long, and the run must be repeated
  after that.

#### Checking a release

Download the tarball **from the release page** (or `gh release download v<version> -R <owner>/bs-arm64`)
and run both checks. The attestation must name this repository, `release.yml` and `refs/heads/master`.
Dry-run and draft builds name another branch, so they don't pass. A rejected master run passes this
check too, which is why the file must come from the published release:

```sh
sha256sum -c bs-arm64-<version>-<proton>.tar.gz.sha256
gh attestation verify bs-arm64-<version>-<proton>.tar.gz -R <owner>/bs-arm64 \
  --signer-workflow <owner>/bs-arm64/.github/workflows/release.yml --source-ref refs/heads/master \
  --deny-self-hosted-runners
```

On Windows, `Get-FileHash` gives the SHA-256 to compare with the `.sha256` file. The same check
works for `bs-arm64-manifest.json`.

To build the same files by hand (for testing; releases come from the workflow), for every pin set:

```sh
bash -n build.sh && bash -n sdk-build.sh && sh -n install/bs-arm64.sh && python3 -m unittest discover -s tests
export BS_ARM64_VERSION=v0.5.2.1 BS_ARM64_REPO_URL=https://github.com/<owner>/bs-arm64
./sdk-build.sh && ./sdk-build.sh package
for pins in proton/*.env; do t=$(basename "$pins" .env); BS_ARM64_PROTON=$t ./sdk-build.sh && BS_ARM64_PROTON=$t ./sdk-build.sh package; done
```

Set `BS_ARM64_REPO_URL` to the repository the release is built from. It goes into `SOURCES.md`,
the source offer for the LGPL parts, and otherwise defaults to the upstream repository.

When Valve updates Proton ARM64, follow the steps below and build a new release.

## The installer

`install/bs-arm64.sh` starts the Python package `install/bs_arm64`; its `__init__.py` lists the
modules, one job each. Keep it to the Python standard library: it runs on the device as is.

```sh
python3 -m unittest discover -s tests     # all tests; no Wine, Proton or downloads needed
```

`tests/fixture.py` builds a fake device (HOME with Steam, a stub Proton, a prefix, an instance);
`tests/test_contract.py` pins down what BSManager relies on (docs/INSTALL.md, "For launchers").

## Keeping in sync with Proton

`lsteamclient_a64.dll` and `wineopenxr_a64.dll` must match the Proton version that runs the game.
Their unix halves are Proton's own `.so` files, and the parameter structs and call numbers can change
between versions. When Steam updates "Proton 11.0 (ARM64)":

1. Read the new version from `<Proton dir>/version` (for example `proton-11.0-2e-arm64`).
2. Compare its `lsteamclient/` and `wineopenxr/` and its `wine` and `dxvk` submodules with
   `PROTON_TAG`'s (`git diff proton-11.0-2c proton-11.0-2e -- lsteamclient wineopenxr wine dxvk` in a
   Proton checkout).
3. If `lsteamclient/` and `wineopenxr/` are unchanged, the build can stay. Test it with the new
   Proton on the device, then add the tag to the `PROTON_TAGS` of that build's pin set.
4. Otherwise add a pin set `proton/<tag>.env` (like `proton/proton-11.0-3.env`): `PROTON_TAG` the
   new tag, `PROTON_COMMIT` its commit (`git rev-parse <tag>^{commit}`), `WINE_COMMIT` and
   `DXVK_COMMIT` its submodule commits (`git ls-tree <tag> wine dxvk`), `PROTONSDK_IMAGE` its SDK
   image with the digest the `inspect-sdk-image` workflow reports, `PROTON_TAGS` the new tag alone.
   Build it with `BS_ARM64_PROTON=<tag> ./sdk-build.sh`, test, and package. `fetch` checks these
   pins against Valve's tag (online, until they have passed once) and Proton's submodules, and stops
   if a checkout is at another commit. Whenever the DXVK or OpenXR-SDK tree differs from its
   patched state, the build resets it to its pinned commit (`DXVK_COMMIT`, `OPENXR_SDK_COMMIT`) and
   re-applies the patches; it stops if a patch no longer applies. Rebase patches in a separate
   clone: `build.sh` discards changes in these checkouts. The release then serves both the old and
   the new Proton versions. Drop a pin set once its Proton versions are no longer worth serving.

`PROTON_TAG` is the Proton version the DLLs are built against; `PROTON_TAGS` lists the Proton
versions the build works with. Only versions tested on the Steam Frame go into `PROTON_TAGS`.

## Checks

- Every native DLL must be plain ARM64: PE machine `IMAGE_FILE_MACHINE_ARM64` (`0xaa64`) and no
  ARM64X/ARM64EC (CHPE) metadata or hybrid sections. `./sdk-build.sh package` checks this
  (`src/check_dlls.py`).
- Every native DLL must have a zero link timestamp (COFF header and debug directory), so two
  builds of the same pins can be compared byte for byte. `build.sh` links with
  `--no-insert-timestamp` (`-timestamp:0` for Wine, which links MSVC-style); `src/check_dlls.py`
  catches any link that missed it.
- The release tarball of one commit and version is byte-identical on every build: file times are
  the commit time (`SOURCE_DATE_EPOCH`), owner, order and permissions are fixed, and gzip stores no
  timestamp or name. `SOURCES.md` names the commit, so another commit gives a different tarball.
- `steam_api64.dll` must export every function the Steamworks SDK headers declare (all `S_API`
  declarations except the separate encrypted-app-ticket library), plus the older SDKs' entry
  points. The `steam-api` step checks the SDK functions (`src/steam-api/check_exports.py`).
- [tools/smoketest.cpp](../tools/smoketest.cpp): a minimal ARM64 exe that loads `lsteamclient_a64.dll`
  and prints your SteamID, login state, app ID and persona name. Build it in the SDK image after a
  build (so `obj/steam-api` exists), then run it:
  ```sh
  image=$(sed -n 's/^PROTONSDK_IMAGE=//p' versions.env)
  docker run --rm --user "$(id -u):$(id -g)" --mount "type=bind,src=$PWD,dst=$PWD" -w "$PWD" \
      --entrypoint /opt/llvm-mingw/bin/aarch64-w64-mingw32-clang++ "$image" \
      -O2 -Iobj/steam-api/inc -Isrc/steam-api \
      tools/smoketest.cpp obj/steam-api/flat_generated.o -o smoketest.exe -static
  # on the device, with WINEDLLPATH set up and lsteamclient_a64.dll next to the exe:
  WINEDLLPATH=… proton run smoketest.exe   # writes the result to Z:\home\steamos\smoke.log
  ```
- [tools/loadtest.c](../tools/loadtest.c): `LoadLibrary` any DLL and print the error; run with
  `WINEDEBUG=+loaddll,+module` to see why a module fails to load.
