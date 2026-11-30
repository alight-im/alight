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
# An existing release is resumable only when it is the release this automation
# would have created: not a draft, aimed at the same target commit and with
# the prerelease flag implied by the tag. Anything else is foreign release
# state, not a partial automation attempt; uploading into it could publish the
# binaries under the wrong release metadata or leave them inside an invisible
# draft, so it is refused rather than retried.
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

# The tag grammar admits a semver-style suffix after the numeric version.
# Such a tag is a prerelease on GitHub as well as in the version contract;
# creating it as a final release would mislead both users and update tooling.
expected_prerelease=false
if [[ $tag =~ -[0-9]+\.[0-9]+(\.[0-9]+)?-[A-Za-z0-9.]+$ ]]; then
    expected_prerelease=true
fi

release_state() {
    gh release view "$tag" \
        --json isDraft,isPrerelease,targetCommitish \
        --jq '"\(.isDraft) \(.isPrerelease) \(.targetCommitish)"'
}

publish_release() {
    if state=$(release_state 2>/dev/null); then
        read -r is_draft is_prerelease target_commitish <<<"$state"
        if [ "$is_draft" != false ]; then
            echo "release $tag is a draft; refusing to treat foreign unpublished state as a resumable release" >&2
            exit 1
        fi
        if [ "$target_commitish" != "$target" ]; then
            echo "release $tag targets $target_commitish, not $target; refusing to upload into foreign release state" >&2
            exit 1
        fi
        if [ "$is_prerelease" != "$expected_prerelease" ]; then
            echo "release $tag has prerelease=$is_prerelease, expected $expected_prerelease; refusing to upload into foreign release state" >&2
            exit 1
        fi
        # A previous attempt can create the release and then fail while
        # uploading. Resuming at the same commit replaces every generated
        # asset instead of being permanently blocked by the tag.
        echo "release $tag exists; replacing its generated assets"
        gh release upload "$tag" "$dist"/* --clobber || return
    else
        create_args=(release create "$tag" --target "$target" --title "$tag")
        if [ "$expected_prerelease" = true ]; then
            create_args+=(--prerelease)
        fi
        if [ -n "$notes_file" ]; then
            create_args+=(--notes-file "$notes_file")
        else
            create_args+=(--generate-notes)
        fi
        create_args+=("$dist"/*)
        gh "${create_args[@]}" || return
    fi
}

if ! publish_release; then
    echo "publication attempt failed; retrying once after a backoff" >&2
    sleep "${RELEASE_RETRY_BACKOFF:-20}"
    publish_release
fi
