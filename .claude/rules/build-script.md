---
paths:
  - "build.sh"
  - "sdk-build.sh"
  - "patches/**"
  - "src/**"
---

# build.sh invariants

- It runs only inside the pinned SDK image (`BS_ARM64_SDK_IMAGE` must equal `PROTONSDK_IMAGE`);
  `sdk-build.sh` starts it as the calling user with `--pull=never`. Keep both.
- Fetching: Proton, OpenXR-SDK and BSIPA go through `check_tag` before they are fetched; Wine and
  DXVK through `check_proton_submodules`; files through `fetch_file` (HTTPS only, SHA-256 checked
  before the file is kept). A checkout is used only after `require_head` confirms the pinned commit.
- `retry` wraps plain commands only: inside it `set -e` is suspended, so a wrapped shell function
  would hide its own failures. curl uses its own `--retry` (which skips permanent errors).
- Patches apply without fuzz onto clean pinned sources: `patch_checkout` (`git apply --check`
  first) for DXVK and OpenXR-SDK, and `patch --fuzz=0` onto a `git archive` copy for
  the Wine runtime. If a patch stops applying after a pin change, rebase the patch; never loosen
  the apply (no fuzz, `--3way` or `--reject`).
- Every link uses the reproducibility flags (`REPRO_LDFLAGS`; Wine links MSVC-style and uses
  `WINE_REPRO_LDFLAGS`). `src/check_dlls.py` fails the package step on a non-zero link timestamp,
  a non-ARM64 machine or an ARM64X/ARM64EC image; a new DLL goes into `RELEASE_DLLS` so it is checked.
- Meson runs with `--wrap-mode=nodownload`: subprojects come only from pinned submodules.
- Changing build inputs or flags must invalidate old output: see `BUILD_STAMP` and the Wine
  runtime fingerprint.
- Valve's Wine checkout is never patched in place: `step_wine_tools` only generates files in it
  (autoreconf, make_specfiles, make_makefiles, make_vulkan), and the patched Wine runtime builds
  from a copy.
