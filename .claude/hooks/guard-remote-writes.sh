#!/usr/bin/env bash
# PreToolUse hook (Bash and PowerShell): in this repository only the maintainer writes to GitHub
# (pushes, tags, workflow runs, releases, issues, comments, settings), so every change that leaves
# this machine has been seen by a person. The deny rules in .claude/settings.json catch the plain
# forms; this hook also catches variants they don't see, such as `git -C . push`, `git push;` or a
# command inside `sh -c '...'`. It is a guardrail against mistakes, not a security boundary (git
# aliases or plumbing could still push), and it reads the whole hook input as text (no jq), so text
# that merely mentions such a command, e.g. in a commit message or grep pattern, is blocked too.
input=$(cat)

block() {
    echo "Blocked by .claude/hooks/guard-remote-writes.sh: $1. In this repository only the maintainer writes to GitHub; ask them instead." >&2
    exit 2
}

# Start of a command: start of input, a non-word character, or an escaped newline/tab in the JSON.
start='(^|[^[:alnum:]_.-]|\\[nrt])'

# push as git's subcommand, after any global options (-C dir, -c key=value, --flags)
if grep -Eq "${start}git(\.exe)?([[:space:]]+(-C[[:space:]]+[^[:space:]]+|-c[[:space:]]+[^[:space:]]+|--?[[:alnum:]-]+(=[^[:space:]]+)?))*[[:space:]]+push([^[:alnum:]_-]|\$)" <<<"$input"; then
    block "git push"
fi

# gh: only read-only commands pass. Everything else (create, edit, merge, comment, run, rerun,
# delete, sync, secret, ...) is a write to GitHub.
while read -r group verb; do
    case "$group" in
        api|version|help|--version|--help|'') continue ;;     # gh api is checked below
        search|browse|status) continue ;;
        auth) [ "$verb" = status ] && continue; block "gh auth $verb (may print or widen the token)" ;;
    esac
    case "$verb" in
        view|list|status|diff|checks|watch|download|verify|verify-asset|'') ;;
        *) block "gh $group $verb (a GitHub write, or not known to be read-only)" ;;
    esac
done < <(grep -oE "${start}gh(\.exe)?[[:space:]]+[[:alnum:]-]+([[:space:]]+[[:alnum:]-]+)?" <<<"$input" |
         sed -E 's/^.*gh(\.exe)?[[:space:]]+//')

# gh api is read-only only with GET: an explicit write method, or fields without an explicit GET
# (gh then sends POST), is a write.
if grep -Eq "${start}gh(\.exe)?[[:space:]]+api" <<<"$input"; then
    if grep -Eiq '(-X|--method)[[:space:]=]*(POST|PUT|PATCH|DELETE)' <<<"$input" ||
       { grep -Eq '[[:space:]](-f|-F|--field|--raw-field|--input)([[:space:]=]|[[:alnum:]])' <<<"$input" &&
         ! grep -Eiq '(-X|--method)[[:space:]=]*GET' <<<"$input"; }; then
        block "a GitHub API write through gh api"
    fi
fi
exit 0
