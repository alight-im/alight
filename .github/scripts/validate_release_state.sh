#!/bin/bash
# Validate that an existing GitHub release is still the automation-owned
# release the current workflow run may mutate or treat as publication
# evidence. The tag ref must still resolve to the released commit (through
# an annotated tag object when necessary), the release must be non-draft,
# target that commit, carry the prerelease shape implied by the tag and carry
# a resumable automation marker. RELEASE_TAG_STATE applies the same rule as
# publication: when the tag was absent during planning only this run's marker
# is acceptable, while a tag that already existed may resume an earlier
# automation run at the same commit.
#
# Publication validates this state immediately before uploading assets;
# reconciliation and round-trip verification validate it again before their
# own asset mutation or evidence gathering. A release replaced, re-targeted
# or re-tagged after publication is foreign state, not a place to delete
# assets or a byte stream that proves what this run published.
#
# Usage: validate_release_state.sh <tag> <target-sha>
# Requires gh on PATH authenticated through GH_TOKEN. RELEASE_RUN_ID must
# carry the numeric GitHub Actions workflow run id and RELEASE_TAG_STATE the
# plan-time tag state (`absent` or `matching`). The retry backoff in seconds
# is RELEASE_RETRY_BACKOFF (default 10).
set -euo pipefail

if [ "$#" -ne 2 ]; then
    echo "usage: validate_release_state.sh <tag> <target-sha>" >&2
    exit 2
fi
tag=$1
target=$2

case "$target" in
    ''|*[!0-9a-f]*)
        echo "target '$target' is not a lowercase hexadecimal object id" >&2
        exit 2
        ;;
esac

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

expected_prerelease=false
if [[ $tag =~ -[0-9]+\.[0-9]+(\.[0-9]+)?-[A-Za-z0-9.]+$ ]]; then
    expected_prerelease=true
fi

# Resolve a tag ref to the commit it ultimately names. Lightweight refs name
# the commit directly; annotated refs first name the tag object, whose object
# is then read through GitHub's git object API.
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
    echo "tag $tag exists at $existing, not $target; refusing to use a moved or conflicting tag" >&2
    exit 1
}

# Every read is retried once because it is read-only. A wrong tag, target,
# prerelease flag or marker is deterministic foreign state and is never
# retried into an acceptance.
ref_verified=0
for attempt in 1 2; do
    if existing=$(tag_ref_commit 2>/dev/null); then
        require_tag_target "$existing"
        ref_verified=1
        break
    fi
    echo "tag ref inspection attempt $attempt failed" >&2
    [ "$attempt" -lt 2 ] && sleep "${RELEASE_RETRY_BACKOFF:-10}"
done
if [ "$ref_verified" -ne 1 ]; then
    echo "could not verify that tag $tag still points at $target" >&2
    exit 1
fi

release_state() {
    gh release view "$tag" \
        --json isDraft,isPrerelease,targetCommitish \
        --jq '"\(.isDraft) \(.isPrerelease) \(.targetCommitish)"'
}

release_body() {
    gh release view "$tag" --json body --jq .body
}

state=
state_fetched=0
for attempt in 1 2; do
    if state=$(release_state 2>/dev/null); then
        state_fetched=1
        break
    fi
    echo "release state inspection attempt $attempt failed" >&2
    [ "$attempt" -lt 2 ] && sleep "${RELEASE_RETRY_BACKOFF:-10}"
done
if [ "$state_fetched" -ne 1 ]; then
    echo "could not inspect release $tag" >&2
    exit 1
fi

read -r is_draft is_prerelease target_commitish <<<"$state"
if [ "$is_draft" != false ]; then
    echo "release $tag is a draft; refusing to treat foreign unpublished state as a resumable release" >&2
    exit 1
fi
if [ "$target_commitish" != "$target" ]; then
    echo "release $tag targets $target_commitish, not $target; refusing to use foreign release state" >&2
    exit 1
fi
if [ "$is_prerelease" != "$expected_prerelease" ]; then
    echo "release $tag has prerelease=$is_prerelease, expected $expected_prerelease; refusing to use foreign release state" >&2
    exit 1
fi

body=
body_fetched=0
for attempt in 1 2; do
    if body=$(release_body 2>/dev/null); then
        body_fetched=1
        break
    fi
    echo "release notes inspection attempt $attempt failed" >&2
    [ "$attempt" -lt 2 ] && sleep "${RELEASE_RETRY_BACKOFF:-10}"
done
if [ "$body_fetched" -ne 1 ]; then
    echo "could not inspect the release notes for $tag" >&2
    exit 1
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
    echo "release $tag does not carry a resumable automation marker; refusing to use foreign or same-tag race state" >&2
    exit 1
fi

echo "release $tag still matches $target and its automation marker"
