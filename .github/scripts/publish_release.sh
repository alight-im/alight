#!/bin/bash
# Publish a release: create it with the planned assets, or — when a previous
# attempt already created the release at this commit and then failed partway
# — resume by replacing every generated asset instead of being permanently
# blocked by the existing tag. Assets a superseded plan left behind are
# reconciled separately by reconcile_release_assets.sh.
#
# Publication is idempotent: creation includes the deterministic notes and
# asset bytes, while upload uses --clobber. If the network drops a response
# after GitHub applied the mutation, one retry after a backoff sees the
# release and completes the upload rather than either missing that partial
# success or masking a persistent failure as green.
#
# Usage: publish_release.sh <tag> <dist-dir> <target-sha> [notes-file]
# Requires gh on PATH authenticated through GH_TOKEN. The retry backoff in
# seconds is RELEASE_RETRY_BACKOFF (default 20).
set -euo pipefail

if [ "$#" -lt 3 ] || [ "$#" -gt 4 ]; then
    echo "usage: publish_release.sh <tag> <dist-dir> <target-sha> [notes-file]" >&2
    exit 2
fi

tag=$1
dist=$2
target=$3
notes_file=${4:-}

if [ ! -d "$dist" ]; then
    echo "dist directory $dist does not exist" >&2
    exit 2
fi

shopt -s nullglob
assets=("$dist"/*)
if [ "${#assets[@]}" -eq 0 ]; then
    # Publishing a release with no binaries is never correct here: the plan
    # promised an exact artifact set and an empty dist means the download or
    # extraction lost it. Refuse rather than create an empty release.
    echo "dist directory $dist carries no assets; refusing to publish" >&2
    exit 1
fi

publish_release() {
    if gh release view "$tag" >/dev/null 2>&1; then
        # A previous attempt can create the release and then fail while
        # uploading. Resuming at the same commit replaces every generated
        # asset instead of being permanently blocked by the tag.
        echo "release $tag exists; replacing its generated assets"
        gh release upload "$tag" "$dist"/* --clobber || return
    elif [ -n "$notes_file" ]; then
        gh release create "$tag" --target "$target" --title "$tag" \
            --notes-file "$notes_file" "$dist"/* || return
    else
        gh release create "$tag" --target "$target" --title "$tag" \
            --generate-notes "$dist"/* || return
    fi
}

if ! publish_release; then
    echo "publication attempt failed; retrying once after a backoff" >&2
    sleep "${RELEASE_RETRY_BACKOFF:-20}"
    publish_release
fi
