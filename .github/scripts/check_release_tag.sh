#!/bin/bash
# Check whether a release tag is absent or already points at the commit this
# workflow is releasing. A tag at any other commit is a conflict; a tag at
# this commit means an earlier publication attempt can be resumed. Annotated
# tags are compared through their peeled commit.
#
# Usage: check_release_tag.sh <tag> <expected-commit>
set -euo pipefail

if [ "$#" -ne 2 ]; then
    echo "usage: check_release_tag.sh <tag> <expected-commit>" >&2
    exit 2
fi
tag=$1
expected=$2

# The tag check is read-only, so retrying it cannot change the state being
# measured. A transient network failure must not fail a release after its
# whole build matrix merely because the first ls-remote response dropped.
fetched=0
existing=
for attempt in 1 2; do
    if existing=$(git ls-remote --tags origin \
        "refs/tags/$tag" "refs/tags/$tag^{}"); then
        fetched=1
        break
    fi
    echo "tag check attempt $attempt failed" >&2
    [ "$attempt" -lt 2 ] && sleep 10
done
if [ "$fetched" -ne 1 ]; then
    echo "could not check whether tag $tag exists on origin" >&2
    exit 1
fi
if [ -z "$existing" ]; then
    echo "tag $tag does not exist yet"
    exit 0
fi

target=$(printf '%s\n' "$existing" | awk \
    -v ref="refs/tags/$tag^{}" '$2 == ref { print $1; exit }')
if [ -z "$target" ]; then
    target=$(printf '%s\n' "$existing" | awk \
        -v ref="refs/tags/$tag" '$2 == ref { print $1; exit }')
fi
if [ "$target" != "$expected" ]; then
    echo "tag $tag already exists at $target, not $expected" >&2
    exit 1
fi

echo "tag $tag already points at this commit; publication is resumable"
