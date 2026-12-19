---
paths:
  - "install/**"
  - "tests/**"
  - "tools/pin_unity.py"
---

# Installer (install/bs_arm64) and its tests

- Python standard library only, 3.10+. It runs on the device with `python3 -I`.
- BSManager parses its output: error codes (`errors.Code`), `--json` lines, `status` fields and
  the `.bs-arm64/` files are a contract (tests/test_contract.py). Add new behaviour under existing
  codes. A breaking change needs `API_VERSION` raised and a BSManager change.
- Downloads: HTTPS only, redirects included (plain HTTP only to loopback, from loopback).
  Package entries must stay inside the target dir.
- Unity files: `fetch.fetch()` installs nothing that doesn't match the engine's SHA-256 pins:
  packages are hashed as they stream, extracted files and the patched OpenXR DLL are checked, and
  the cache is re-checked on every run. Never add a flag or env var that skips this; an engine
  without pins is refused.
- `openxr_patch.py`'s output is pinned (`*_OPENXR_PATCHED_SHA256`). Changing the bytes it produces
  needs new pins from a pin-unity run.
- Tests run the real CLI from a per-test copy of the installer, whose `versions.env` pins the
  fake packages (`Fixture.pin_unity`). Pin new fake data the same way; don't weaken production code
  for tests.
- There may be no local Python; CI runs the tests. Read changes with care and say when they
  haven't run.
