---
name: upstream-sync
description: Bring bug fixes and new features from upstream DaVarga/bs-arm64 into this hardened fork without losing its pins and checks. Use when asked to pull, sync, merge or cherry-pick from upstream, or to check what upstream changed.
---

# Sync from upstream (DaVarga/bs-arm64)

Upstream changes are welcome; they come in through the same checks as everything else. Work on a
new local branch off `hardening`; the maintainer pushes.

1. Fetch and list what is new (read-only):
   `git fetch upstream` then `git log --oneline --no-merges hardening..upstream/master`.
   The `upstream` remote should have pushing disabled (`git remote get-url --push upstream`
   should print `DISABLED`; the maintainer sets that with `git remote set-url --push upstream DISABLED`).
   Commits this fork already carries in another form show up too; `git cherry -v hardening upstream/master`
   marks those that are patch-identical with `-`.
2. For each upstream commit, read `git show <sha>` and sort it:
   - Fix in code this fork kept as is (installer, patches, src/, docs): bring it in.
   - Change to code this fork kept but hardened (build.sh, sdk-build.sh, the workflows): apply
     its intent by hand inside this fork's checks; a cherry-pick may silently undo one.
   - Version bumps (Proton, Wine, DXVK, OpenXR-SDK, BSIPA, MonoMod, Unity engine, SDK image): don't
     copy the values. Redo the pin with this fork's evidence (`.claude/rules/pins.md`).
   - Changes to anything this fork removed or replaced (the release workflow, the toolchain
     download, unpinned fetches): adapt the intent to this fork's mechanism, or leave it out and
     say why in the summary.
   - Upstream's `.github/workflows/release.yml` shares its path with this fork's write-capable
     release workflow. Never cherry-pick or copy changes to that file; this fork's version is
     maintained here only (`.claude/rules/workflows.md`).
   - Anything that fetches, downloads or executes something new: it needs a pin and a check in
     the same change, as build.sh does for its other inputs.
3. Bring changes in with `git cherry-pick -x <sha>` (the `-x` keeps the upstream reference), one
   upstream fix per ticket. Then amend the title to `BS-XXXX <title>` and drop upstream's body,
   keeping only the `(cherry picked from commit <sha>)` line: the commit conventions in
   CLAUDE.md still apply, so the title replaces the upstream subject. On conflicts, keep this fork's
   checks and re-apply upstream's intent around them.
4. Re-check what the hardening depends on:
   - `bash -n build.sh && bash -n sdk-build.sh && sh -n install/bs-arm64.sh`
   - grep the diff for new `curl`, `wget`, `git clone`, `git fetch`, `pip`, `npm`, `docker pull`,
     `actions/checkout`, `--fuzz`, `git apply --3way`/`--reject`, `permissions:`,
     `uses:`. Each needs a pin and a check.
   - new workflow steps: `permissions: {}`, actions pinned by SHA, no Unity files in artifacts.
   - README "Supply-chain hardening" table and CHANGELOG "Unreleased" still accurate.
5. Have a fresh reviewer agent review each ticket's diff adversarially before committing.
6. Summarize for the maintainer: what came in, what was adapted, what was left out and why. Note
   which workflows the push will run (build, inspect-sdk-image, pin-unity, and the release dry
   run on `hardening`), and that pin-unity must stay green when anything under `install/bs_arm64/`
   changed. Syncing upstream x.y.z makes the next release `x.y.z.1`: note it for the CHANGELOG.

Never merge upstream wholesale (`git merge upstream/master`): it would bring back removed
workflows and unpinned fetches without review.
