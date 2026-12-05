#!/bin/bash
# Require the commit a release is tagged from to be reachable from the
# mirror's mainline. A manual dispatch can run on any ref, and nothing else
# in the release path distinguishes main's reviewed history from an unmerged
# experiment: the reproducibility proof only rebuilds the commit itself, so
# without this check a tag could pin binaries built from code that never
# landed on main — or that later vanishes with its branch, breaking the
# rebuild-from-tag promise every release makes.
#
# Reachability is answered through GitHub's compare endpoint rather than
# local ancestry, because the release jobs check out at the default shallow
# depth and deepening every release checkout to full history would make
# planning expensive for evidence the API already keeps. A base...head
# comparison names head relative to base, so base=<commit> head=<branch> is
# `identical` when the release is the mainline head itself and `ahead` when
# the mainline has since advanced past the commit as an ancestor. `behind`
# means the commit carries commits the mainline does not — unmerged work —
# and `diverged` means the two histories parted; both are refused, as is any
# answer the API cannot give, because publication must fail closed rather
# than guess ancestry. The reachability verdict is re-run after the build
# matrix alongside the tag check: ancestry itself is stable, but a rewritten
# mainline can unmoor a commit that was reachable when the plan ran.
#
# Usage: check_release_commit.sh <commit> [branch]
# Requires gh on PATH authenticated through GH_TOKEN. The retry backoff in
# seconds is RELEASE_RETRY_BACKOFF (default 10).
set -euo pipefail

if [ "$#" -lt 1 ] || [ "$#" -gt 2 ]; then
    echo "usage: check_release_commit.sh <commit> [branch]" >&2
    exit 2
fi
commit=$1
branch=${2:-main}

# The commit enters the API endpoint's path, so confine it to hexadecimal
# before it ever reaches a URL: anything else is a malformed invocation,
# never something the compare endpoint should interpret.
case "$commit" in
    *[!0-9a-f]*|'')
        echo "commit '$commit' is not a lowercase hexadecimal object id" >&2
        exit 2
        ;;
esac
case "$branch" in
    *[!A-Za-z0-9._/-]*|'')
        echo "branch '$branch' is not a portable ref name" >&2
        exit 2
        ;;
esac

# The comparison is read-only, so retrying it cannot change the state being
# measured. A transient network failure must not fail a release after its
# whole build matrix merely because the first response dropped.
status=
fetched=0
for attempt in 1 2; do
    if status=$(gh api \
        "repos/{owner}/{repo}/compare/$commit...$branch" --jq .status); then
        fetched=1
        break
    fi
    echo "mainline comparison attempt $attempt failed" >&2
    [ "$attempt" -lt 2 ] && sleep "${RELEASE_RETRY_BACKOFF:-10}"
done
if [ "$fetched" -ne 1 ]; then
    echo "could not compare $commit against the $branch mainline" >&2
    exit 1
fi

case "$status" in
    identical)
        echo "release commit is the mainline head"
        ;;
    ahead)
        echo "release commit is reachable from the mainline"
        ;;
    behind)
        echo "release commit carries commits the mainline does not;" \
            "refusing to release unmerged work" >&2
        exit 1
        ;;
    diverged)
        echo "release commit and the mainline have diverged;" \
            "refusing to release unmerged work" >&2
        exit 1
        ;;
    *)
        echo "mainline comparison returned unexpected status '$status'" >&2
        exit 1
        ;;
esac
