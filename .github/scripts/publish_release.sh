#!/bin/bash
# Publish a release: create it with the planned assets, or — when a previous
# automation attempt already created the release at this commit and then
# failed partway — resume by replacing every generated asset instead of being
# permanently blocked by the existing tag. Assets a superseded plan left
# behind are reconciled separately by reconcile_release_assets.sh.
#
# Publication is idempotent: creation includes the deterministic notes and
# asset bytes, while upload uses --clobber. If the network drops a response
# after GitHub applied the mutation, one retry after a backoff sees the
# release and completes the upload rather than either missing that partial
# success or masking a persistent failure as green.
#
# Every automation-created release body carries an invisible HTML comment
# naming the workflow run that created it. An existing release is resumable
# only when it carries a valid automation marker, is not a draft, is aimed at
# the same target commit and has the prerelease flag implied by the tag. When
# the tag was absent during planning, the marker must belong to this workflow
# run: release creation is the atomic same-tag race point, so the losing
# invocation must not treat the winner's release as its own partial success.
# When the tag already existed during planning, an earlier automation run's
# marker remains resumable: that is the documented same-commit publication
# resume path. A hand-made or foreign release at the same target carries no
# valid marker and is refused rather than receiving the assets. Re-running a
# failed job keeps the same workflow run id, so a legitimate retry can resume
# what its earlier attempt created either way.
#
# Packages without stored notes still receive GitHub's generated notes: the
# automation first asks GitHub's generate-notes endpoint for the body, then
# appends the hidden run marker. Creation always uses that complete body
# rather than --generate-notes, because the marker must already be present if
# the create response is lost after GitHub applied it.
#
# Usage: publish_release.sh <tag> <dist-dir> <target-sha> [notes-file]
# Requires gh on PATH authenticated through GH_TOKEN. RELEASE_RUN_ID must
# carry the numeric GitHub Actions workflow run id and RELEASE_TAG_STATE the
# plan-time tag state (`absent` or `matching`). The retry backoff in seconds
# is RELEASE_RETRY_BACKOFF (default 20).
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

run_id=${RELEASE_RUN_ID:-}
if [[ ! $run_id =~ ^[0-9]+$ ]]; then
    echo "RELEASE_RUN_ID must carry the numeric workflow run id" >&2
    exit 2
fi
release_tag_state=${RELEASE_TAG_STATE:-}
case "$release_tag_state" in
    absent|matching) ;;
    *)
        echo "RELEASE_TAG_STATE must be the plan-time tag state 'absent' or 'matching'" >&2
        exit 2
        ;;
esac
automation_marker="<!-- tarwin-release-automation-run:$run_id -->"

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

prepared_notes=$(mktemp "${TMPDIR:-/tmp}/tarwin-release-notes.XXXXXX")
trap 'rm -f "$prepared_notes"' EXIT

release_state() {
    gh release view "$tag" \
        --json isDraft,isPrerelease,targetCommitish \
        --jq '"\(.isDraft) \(.isPrerelease) \(.targetCommitish)"'
}

release_body() {
    gh release view "$tag" --json body --jq .body
}

prepare_notes() {
    : > "$prepared_notes"
    if [ -n "$notes_file" ]; then
        cat "$notes_file" > "$prepared_notes" || return
    else
        # The endpoint accepts a not-yet-created tag and produces the same
        # generated-notes body as release creation, while letting the
        # automation append the identity marker before the atomic create.
        gh api "repos/{owner}/{repo}/releases/generate-notes" \
            -f "tag_name=$tag" -f "target_commitish=$target" \
            --jq .body > "$prepared_notes" || return
    fi
    printf '\n%s\n' "$automation_marker" >> "$prepared_notes"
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
        if ! body=$(release_body 2>/dev/null); then
            echo "could not inspect the release notes for $tag" >&2
            return 1
        fi
        current_run_marker=false
        earlier_run_marker=false
        if printf '%s\n' "$body" | grep -Fqx -- "$automation_marker"; then
            current_run_marker=true
        elif [ "$release_tag_state" = matching ] && printf '%s\n' "$body" | \
                grep -Eqx '^<!-- tarwin-release-automation-run:[0-9]+ -->$'; then
            earlier_run_marker=true
        fi
        if [ "$current_run_marker" != true ] && [ "$earlier_run_marker" != true ]; then
            echo "release $tag does not carry a resumable automation marker; refusing to upload into foreign or same-tag race state" >&2
            exit 1
        fi
        # A previous attempt can create the release and then fail while
        # uploading. Resuming replaces every generated asset instead of being
        # permanently blocked by the tag. The plan-time tag state is what
        # distinguishes that legitimate resume from the loser of a same-tag
        # race: a tag absent during planning cannot legitimately gain another
        # run's release before this run publishes.
        echo "release $tag exists with a resumable automation marker; replacing its generated assets"
        gh release upload "$tag" "$dist"/* --clobber || return
    else
        prepare_notes || return
        create_args=(release create "$tag" --target "$target" --title "$tag" \
            --notes-file "$prepared_notes")
        if [ "$expected_prerelease" = true ]; then
            create_args+=(--prerelease)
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
