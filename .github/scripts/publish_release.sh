#!/bin/bash
# Publish a release: create it with the planned assets, or — when a previous
# automation attempt already created the release at this commit and then
# failed partway — resume by replacing every generated asset instead of being
# permanently blocked by the existing tag. Assets a superseded plan left
# behind are reconciled separately by reconcile_release_assets.sh.
#
# Publication is idempotent: creation carries the complete notes,
# while upload uses --clobber. If the network drops a response after GitHub
# applied the tag creation, release creation or upload, one retry after a
# backoff sees the applied state and completes the upload rather than either
# missing that partial success or masking a persistent failure as green.
#
# Tag creation is atomic before release creation. GitHub release creation
# ignores the requested target when the tag already exists, so treating the
# release create call itself as the same-tag race point would let a tag
# created at another commit after the final check receive this run's release.
# The automation therefore creates or verifies refs/tags/<tag> through the
# Git refs API first: creation fails when any ref already exists, while a
# correct existing lightweight or annotated tag is accepted and a wrong one
# is refused. The release is then created without assets and its target,
# prerelease state and automation marker are verified before the first byte
# is uploaded, so even a tag mutation inside GitHub's create window cannot
# attach binaries to foreign state.
#
# Every automation-created release body carries an invisible HTML comment
# naming the workflow run that created it. An existing release is resumable
# only when it carries a valid automation marker, is not a draft, is aimed at
# the same target commit and has the prerelease flag implied by the tag. When
# the tag was absent during planning, the marker must belong to this workflow
# run: release creation is the atomic same-release race point once the
# correct tag exists, so the losing invocation must not treat the winner's
# release as its own partial success. When the tag already existed during
# planning, an earlier automation run's marker remains resumable: that is
# the documented same-commit publication resume path. A hand-made or foreign
# release at the same target carries no valid marker and is refused rather
# than receiving the assets. Re-running a failed job keeps the same workflow
# run id, so a legitimate retry can resume what its earlier attempt created
# either way.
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

# Resolve a tag ref to the commit it ultimately names. Lightweight refs name
# the commit directly; annotated refs first name the tag object, whose object
# is then read through GitHub's git object API. Accepting both keeps the
# pre-existing-tag resume path consistent with check_release_tag.sh's peeled
# comparison instead of mistaking an annotated tag for a wrong commit.
tag_ref_commit() {
    object=$(gh api "repos/{owner}/{repo}/git/ref/tags/$tag" \
        --jq '"\(.object.type) \(.object.sha)"') || return
    read -r object_type object_sha <<<"$object"
    case "$object_type" in
        commit)
            printf '%s\n' "$object_sha"
            ;;
        tag)
            gh api "repos/{owner}/{repo}/git/tags/$object_sha" \
                --jq .object.sha
            ;;
        *)
            return 1
            ;;
    esac
}

require_tag_target() {
    existing=$1
    if [ "$existing" = "$target" ]; then
        return 0
    fi
    echo "tag $tag exists at $existing, not $target; refusing to publish through a moved or conflicting tag" >&2
    exit 1
}

# Create the tag ref before creating the release. Ref creation is GitHub's
# atomic compare-and-create operation for this race: it fails when the ref
# already exists instead of silently adopting a tag at another commit. A
# dropped response can still mean GitHub applied the create, so that case is
# accepted only after a fresh read proves the ref names this commit.
ensure_tag_ref() {
    if existing=$(tag_ref_commit 2>/dev/null); then
        require_tag_target "$existing"
        echo "tag $tag already points at this commit"
        return 0
    fi
    if gh api "repos/{owner}/{repo}/git/refs" \
        -f "ref=refs/tags/$tag" -f "sha=$target" >/dev/null; then
        echo "created tag $tag at $target before publication"
        return 0
    fi
    echo "tag ref creation response failed; checking whether it was applied" >&2
    sleep "${RELEASE_RETRY_BACKOFF:-20}"
    if existing=$(tag_ref_commit 2>/dev/null); then
        require_tag_target "$existing"
        echo "tag ref creation was applied despite the failed response"
        return 0
    fi
    return 1
}

# The ref itself is mutable, so the pre-create compare-and-create is not
# enough evidence by the time assets are uploaded. Re-read it immediately
# before the upload: a missing or unreadable ref is retried as environmental,
# while a ref at another commit is foreign state and stops the binary upload.
verify_tag_ref_before_upload() {
    if existing=$(tag_ref_commit 2>/dev/null); then
        require_tag_target "$existing"
        return 0
    fi
    echo "could not verify that tag $tag still points at $target before upload" >&2
    return 1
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

validate_release_shape() {
    state=$1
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
}

publish_release() {
    if state=$(release_state 2>/dev/null); then
        validate_release_shape "$state" || return
        # A previous attempt can create the release and then fail while
        # uploading. Resuming replaces every generated asset instead of being
        # permanently blocked by the tag. The plan-time tag state is what
        # distinguishes that legitimate resume from the loser of a same-tag
        # race: a tag absent during planning cannot legitimately gain another
        # run's release before this run publishes.
        echo "release $tag exists with a resumable automation marker; replacing its generated assets"
    else
        ensure_tag_ref || return
        prepare_notes || return
        create_args=(release create "$tag" --target "$target" --title "$tag" \
            --notes-file "$prepared_notes")
        if [ "$expected_prerelease" = true ]; then
            create_args+=(--prerelease)
        fi
        gh "${create_args[@]}" || return
        if ! state=$(release_state 2>/dev/null); then
            echo "could not inspect release $tag after creating it" >&2
            return 1
        fi
        validate_release_shape "$state" || return
        echo "created release $tag without assets; verified its target before uploading"
    fi
    verify_tag_ref_before_upload || return
    gh release upload "$tag" "${assets[@]}" --clobber || return
}

if ! publish_release; then
    echo "publication attempt failed; retrying once after a backoff" >&2
    sleep "${RELEASE_RETRY_BACKOFF:-20}"
    publish_release
fi
