# bs-arm64 (supply-chain-hardened fork)

Native Windows ARM64 Beat Saber under ARM64 Proton. `build.sh` builds the open-source DLLs inside
Valve's Proton SDK image; `install/bs-arm64.sh` (Python stdlib, `install/bs_arm64/`) installs them
plus Unity's ARM64 player into a game instance. The README's "Supply-chain hardening" section lists
what this fork checks; keep it accurate when a check changes.

## Layout

- `build.sh`: every build step; `sdk-build.sh` runs it in the pinned SDK image (Docker)
- `versions.env`: the default pin set; `proton/<tag>.env`: overrides for other Proton versions
- `patches/`: applied onto pinned checkouts; `src/`: our own native code and output checks
- `install/bs_arm64/`: the installer; `tests/`: its tests (run the real CLI against fakes)
- `tools/pin_unity.py` + `.github/workflows/pin-unity.yml`: derive the Unity SHA-256 pins
- `.github/workflows/`: `build.yml` (tests, build and package; its artifacts are the release
  tarballs, which hold no Unity files), `inspect-sdk-image.yml` (toolchain probes), `pin-unity.yml`,
  `release.yml` (master: attested release of a new CHANGELOG version; hardening: dry run;
  release-test: draft release)

## Trust model (don't weaken)

- Trusted as shipped: Valve's Proton SDK image (pinned by digest), ValveSoftware Proton/Wine/DXVK,
  and what those repositories pin. Khronos OpenXR-SDK and BSIPA: through their release tags.
  Unity: only through its signatures (pin-unity) and the resulting SHA-256 pins.
- Every other input the build or installer uses is pinned by commit or SHA-256 and checked before
  use. (`MONOMOD_COMMIT` only names the source in SOURCES.md; the package itself is SHA-256
  pinned.) A new input gets a pin and a check in the same change; never "fetch latest".
- A commit fetched by id from GitHub can come from any fork in the network: pin commits that are
  release tags (`check_tag`) or gitlinks of an already-checked commit (`check_proton_submodules`).
- Checks fail closed. No skip flags, env overrides or "trust on first use" for any pin.
- No secrets in CI, and workflows keep `permissions: {}`. The only exceptions are in release.yml:
  plan reads the release environment (`actions: read`), attest gets only the OIDC token and
  attestation write, and publish gets `contents: write` (plus `actions: read`). Publish
  runs in the protected `release` environment, only after the maintainer's approval, and runs no
  repository code: only the artifact download, `git ls-remote`, `jq` and `gh`, on the files we built.
- Actions are pinned by full commit SHA, and Unity's files never leave a runner (the repo is public,
  and so are its artifacts).

## Commands

- Syntax checks (no Docker needed): `bash -n build.sh && bash -n sdk-build.sh && sh -n install/bs-arm64.sh`
- Installer tests: `python3 -m unittest discover -s tests` (Python 3.10+; CI runs them)
- Build: `./sdk-build.sh all package` (aarch64 Linux, rootful Docker, a regular clone rather than a
  worktree; CI does this per pin set)
- There may be no local Python or Docker. Then CI is the test: say so instead of claiming a pass.

## Conventions

- Commits: title only, `BS-XXXX <imperative title>` (space, no colon, at most 70 characters), one
  task per commit, no body or trailer; the one exception is the `(cherry picked from commit <sha>)`
  line that `git cherry-pick -x` adds for upstream fixes. The key counter is shared with the
  BSManager fork.
- Before each commit, have a fresh reviewer agent review the staged diff adversarially; fix
  blockers and should-fixes first.
- This is a permanent fork, never upstreamed. Its versions are upstream's version plus a fork
  revision (`0.5.2.1`, `0.5.2.2`, then `0.5.3.1` after syncing upstream 0.5.3), never `-hN`
  suffixes. To release, rename CHANGELOG's `## Unreleased` to `## [x.y.z.n] – YYYY-MM-DD`. The
  maintainer then fast-forwards master to `hardening` (no squash, no rebase-merge).
- Never write to GitHub (pushes, tags, workflow runs and re-runs, releases, PRs, issues, comments,
  repository settings): the maintainer does that. `.claude/settings.json` and
  `.claude/hooks/guard-remote-writes.sh` enforce it as a guardrail. Read-only `gh` (view, list, logs,
  `api` GET) is fine.
- Comments say why (intent, constraint, threat), not what the next line does. Describe upstream
  neutrally: this fork adds defence in depth; it doesn't imply anything about upstream's authors.
- Docs and CHANGELOG ("Unreleased") change in the same commit as the behaviour they describe.
- Don't prepare patches for upstreaming to Valve (Proton's AGENTS.md forbids AI contributions).

## Pulling fixes from upstream

Upstream is DaVarga/bs-arm64 (`upstream` remote). Use the `upstream-sync` skill
(`.claude/skills/upstream-sync/SKILL.md`): fetch, review each upstream commit, bring changes in
one ticket at a time, and re-apply this fork's checks to anything new they fetch or run.
