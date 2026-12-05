#!/bin/bash
# Verify a published release round-trips: every asset GitHub serves must
# download byte-identical to what was built, and the release must carry
# exactly the dist set — no missing, differing or unplanned assets. The
# download starts in an empty scratch directory, so no earlier file can stand
# in for what GitHub serves now. A failed or partial upload that gh did not
# flag surfaces here instead of in a user's broken download.
#
# Before any byte is accepted as evidence the release itself must still be
# the automation-owned release at this commit, validated through
# validate_release_state.sh. A moved tag or replaced release cannot prove
# what this run published merely because it happens to serve matching bytes.
#
# Usage: verify_release_assets.sh <tag> <dist-dir> <verify-dir> <target-sha>
# Requires gh on PATH authenticated through GH_TOKEN. RELEASE_RUN_ID and
# RELEASE_TAG_STATE are required by the release-state validation. The retry
# backoff in seconds is RELEASE_RETRY_BACKOFF (default 15). The verify
# directory is scratch space this script may empty.
set -euo pipefail

if [ "$#" -ne 4 ]; then
    echo "usage: verify_release_assets.sh <tag> <dist-dir> <verify-dir> <target-sha>" >&2
    exit 2
fi

tag=$1
dist=$2
verify=$3
target=$4
scripts=$(cd "$(dirname "$0")" && pwd)

if [ ! -d "$dist" ]; then
    echo "dist directory $dist does not exist" >&2
    exit 2
fi

bash "$scripts/validate_release_state.sh" "$tag" "$target"

# The scratch directory is part of the evidence, not a cache. Empty it before
# the first download as well as before a retry: no stale correct copy from an
# earlier attempt may stand in for bytes GitHub is serving now. The caller
# chooses the path, so refuse the tiny set of spellings that would make that
# explicit emptying destructive rather than scratch setup.
case "$verify" in
    ''|/|.|..)
        echo "verify directory must be a private scratch path" >&2
        exit 2
        ;;
esac
reset_verify_dir() {
    rm -rf "$verify"
    mkdir -p "$verify"
}

reset_verify_dir
if ! gh release download "$tag" --dir "$verify"; then
    # A partial download is not a clean evidentiary base: retrying over it
    # could preserve a truncated file and condemn an otherwise good upload.
    # Discard it before the one retry.
    echo "asset download failed; discarding partial files and retrying once" >&2
    sleep "${RELEASE_RETRY_BACKOFF:-15}"
    reset_verify_dir
    gh release download "$tag" --dir "$verify"
fi

failed=0
for f in "$dist"/*; do
    name=$(basename "$f")
    if [ ! -f "$verify/$name" ]; then
        echo "published release is missing asset $name" >&2
        failed=1
        continue
    fi
    if ! cmp -s "$f" "$verify/$name"; then
        echo "published asset $name differs from the built binary" >&2
        failed=1
    fi
done
for f in "$verify"/*; do
    name=$(basename "$f")
    if [ ! -f "$dist/$name" ]; then
        echo "published release carries unplanned asset $name" >&2
        failed=1
    fi
done
[ "$failed" -eq 0 ] || exit 1
echo "all published assets verified byte-identical"
