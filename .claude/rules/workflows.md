---
paths:
  - ".github/**"
---

# GitHub Actions workflows

- Top-level `permissions: {}`. A job that truly needs a permission declares only that one, and
  the reason goes in a comment.
- Check out with plain git (`git init`, `fetch --depth 1 origin "$GITHUB_SHA"`), not a third-party
  action. Any action that is used is pinned by full commit SHA, with its version in a comment.
- Untrusted text (archive names, tool output from downloads) is printed between
  `::stop-commands::<random token>` and `::<token>::`, and control characters are stripped, so it
  can't inject workflow commands.
- Never upload Unity's files, or anything containing them, as artifacts: the repository and its
  artifacts are public and Unity's files aren't redistributable. Upload only regular files we built.
- Pass values between jobs through `env:`, never by splicing `${{ }}` into a script.
- Shell scripts inside `docker run ... sh -c '...'` are single-quoted: no `'` inside them.
- Only release.yml's publish job may write. The maintainer decided this on 2026-12-21. It runs
  in the protected `release` environment. It only downloads the attested files and runs
  `git ls-remote`, `jq` and `gh`. Keep it that way: no repository code, no checkout, no new tools.
  Its checks of the environment and of version order stay in both plan and publish. Don't add
  another workflow or job that publishes, pushes or holds a write token without the maintainer's
  explicit decision.
- Release files are attested. Never replace an asset on a published release, since it would no
  longer match its attestation. A change ships as a new fork revision.
- GitHub's macOS runners are sometimes unavailable (the job is cancelled while queued). That's
  not a test failure; the maintainer re-runs the job.
