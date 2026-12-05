#!/bin/bash
# Reconcile a published release's asset set to exactly what the plan promised.
# A resumed publication can carry assets an earlier revision of the plan
# generated but this run did not, so anything on the release that is not in
# the dist directory is deleted. Every remote read and the delete mutation
# retry once: the delete is small enough that a dropped response can mean
# GitHub nevertheless applied it, so that case is treated as success only
# after a fresh read proves the asset is gone.
#
# Before any asset is listed for deletion the release itself must still be
# the automation-owned release at this commit, validated through
# validate_release_state.sh. Otherwise a moved tag or replaced release could
# turn reconciliation into a mutation of foreign release state.
#
# Usage: reconcile_release_assets.sh <tag> <dist-dir> <target-sha>
# Requires gh on PATH authenticated through GH_TOKEN. RELEASE_RUN_ID and
# RELEASE_TAG_STATE are required by the release-state validation. The retry
# backoff in seconds is RELEASE_RETRY_BACKOFF (default 10).
set -euo pipefail

if [ "$#" -ne 3 ]; then
    echo "usage: reconcile_release_assets.sh <tag> <dist-dir> <target-sha>" >&2
    exit 2
fi

tag=$1
dist=$2
target=$3
scripts=$(cd "$(dirname "$0")" && pwd)

if [ ! -d "$dist" ]; then
    echo "dist directory $dist does not exist" >&2
    exit 2
fi

bash "$scripts/validate_release_state.sh" "$tag" "$target"

assets=
fetched=0
for attempt in 1 2; do
    if assets=$(gh release view "$tag" --json assets \
        --jq '.assets[].name'); then
        fetched=1
        break
    fi
    echo "asset-list attempt $attempt failed" >&2
    [ "$attempt" -lt 2 ] && sleep "${RELEASE_RETRY_BACKOFF:-10}"
done
[ "$fetched" -eq 1 ] || {
    echo "could not list published assets" >&2; exit 1; }

delete_asset() {
    asset=$1
    if gh release delete-asset "$tag" "$asset" --yes; then
        return 0
    fi
    # The delete mutation is small enough that a dropped response can mean
    # GitHub nevertheless applied it. Treat that as success only after a
    # fresh read proves the asset is gone; if it remains, the first failure
    # was real and one retry is safe.
    echo "delete of $asset failed; checking whether it was applied" >&2
    sleep "${RELEASE_RETRY_BACKOFF:-10}"
    remaining=$(gh release view "$tag" --json assets \
        --jq '.assets[].name') || return
    if ! printf '%s\n' "$remaining" | grep -Fxq -- "$asset"; then
        echo "delete of $asset was applied despite the failed response"
        return 0
    fi
    gh release delete-asset "$tag" "$asset" --yes
}

while IFS= read -r asset; do
    [ -n "$asset" ] || continue
    if [ ! -f "$dist/$asset" ]; then
        echo "deleting stale asset $asset"
        delete_asset "$asset"
    fi
done <<<"$assets"
