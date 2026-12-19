---
paths:
  - "versions.env"
  - "proton/*.env"
---

# Changing pins

A pin is only as good as the evidence behind it. For every changed value, record where it came
from in the comment above it, and verify it in the way listed here:

- `PROTONSDK_IMAGE`: tag plus `@sha256:` digest, taken from the inspect-sdk-image workflow's
  report for that image (add the tag there first). `sdk-build.sh` rejects a value without a digest.
- `PROTON_COMMIT`: must be what Valve's `PROTON_TAG` points to (build.sh checks it online).
  `WINE_COMMIT`/`DXVK_COMMIT`: the gitlinks in that Proton commit (`git ls-tree <commit> wine dxvk`).
- `OPENXR_SDK_COMMIT`, `BSIPA_COMMIT`: the commit the maintainers' release tag points to
  (`git ls-remote <repo> refs/tags/<tag> refs/tags/<tag>^{}`; the peeled `^{}` line for annotated tags).
- `*_SHA256` for downloads: hash the file from the official source, and say in the comment how
  someone else can recompute it.
- `UNITY_<engine>_*`: only from a green pin-unity run (both jobs passed). Name the run. pin-unity
  fails when versions.env differs from what it computes, so a stale pin shows up there.

Proton override files (`proton/<tag>.env`) must set their own `PROTON_TAG`, `PROTONSDK_IMAGE`,
`PROTON_COMMIT`, `WINE_COMMIT` and `DXVK_COMMIT` (build.sh refuses one that doesn't), so an
override can never silently inherit another Proton version's sources. Each pin set serves
different Proton versions (`PROTON_TAGS`), and a test checks that they don't overlap.

Never relax a pin to a branch, a tag name alone, "latest" or a version range.
