#!/bin/bash
# Validate the downloaded release artifact set against the exact set the
# plan promised, then checksum it. A missing artifact means a build leg
# silently produced nothing; an unexpected one means the release would
# publish something nobody planned or validated. Either is refused here
# rather than published. Every planned artifact first has to reproduce the
# name-bound SHA-256 its builder staged beside it: the artifact service is
# transport rather than evidence, and a checksum made only after download
# would fingerprint transfer corruption instead of catching it. The exact
# transfer set is one binary plus one builder digest per planned artifact;
# validated digests are transport metadata and are removed before release
# assets are chosen. Every artifact is then re-validated for object format
# and machine architecture — the artifact round-trip does not preserve
# executable bits and proves nothing about content — and Linux artifacts are
# revalidated for a portable runtime dependency closure and system program
# interpreter before the set gains a checksums.txt so downloads can be
# verified.
#
# Usage: check_release_artifacts.sh <dist-dir> <artifacts-json>
# <artifacts-json> is the plan's artifacts output: a JSON array of the exact
# file names the release must carry. The array is flat, compact and carries
# only artifact names the plan itself generated, so it is read with sed
# rather than jq: depending on a JSON tool the environment does not
# guarantee would make publication fail for environmental reasons.
set -euo pipefail

if [ "$#" -ne 2 ]; then
    echo "usage: check_release_artifacts.sh <dist-dir> <artifacts-json>" >&2
    exit 2
fi
dist=$1
expected_artifacts=$2
scripts=$(cd "$(dirname "$0")" && pwd)

if command -v sha256sum >/dev/null 2>&1; then
    hash_of() { sha256sum "$1" | awk '{print $1}'; }
else
    hash_of() { shasum -a 256 "$1" | awk '{print $1}'; }
fi

if [ ! -d "$dist" ]; then
    echo "$dist is not a directory of downloaded artifacts" >&2
    exit 1
fi

# Expand the compact flat JSON array one name per line. The names come from
# detect_dirty.swift's release products — alphanumeric, dash and underscore
# only — so no escape sequence can ever appear inside one.
case "$expected_artifacts" in
    \[\"*\"\]) ;;
    '[]')
        echo "the release plan promised no binaries" >&2
        exit 1
        ;;
    *)
        echo "artifacts plan is not a non-empty compact JSON array" >&2
        exit 1
        ;;
esac
planned=$(printf '%s' "$expected_artifacts" \
    | sed -e 's/^\["//' -e 's/"\]$//' -e 's/","/\
/g')
expected_count=$(printf '%s\n' "$planned" | sed '/^$/d' | wc -l | tr -d ' ')
[ "$expected_count" -gt 0 ] || {
    echo "the release plan promised no binaries" >&2; exit 1; }

missing=0
while IFS= read -r artifact; do
    [ -n "$artifact" ] || continue
    case "$artifact" in
        *[!A-Za-z0-9_-]*)
            echo "planned artifact name '$artifact' is outside the portable artifact contract" >&2
            exit 1
            ;;
    esac
    if [ ! -f "$dist/$artifact" ]; then
        echo "missing planned artifact $dist/$artifact" >&2
        missing=1
    fi
    if [ ! -f "$dist/$artifact.sha256" ]; then
        echo "missing builder digest $dist/$artifact.sha256" >&2
        missing=1
    fi
done <<<"$planned"

# nullglob keeps an empty download directory empty: without it the glob
# survives as a literal '*' and the count below mistakes it for a file.
# Upload carries exactly one binary and one builder digest per planned
# artifact. Counting the transfer set before removing those digests catches
# both an unplanned upload and a missing sidecar even when the other makes
# the raw file count look right.
shopt -s nullglob
actual=()
for file in "$dist"/*; do
    actual+=("$(basename "$file")")
done
actual_count=${#actual[@]}
expected_transfer_count=$((expected_count * 2))
if [ "$actual_count" -ne "$expected_transfer_count" ]; then
    echo "artifact transfer count $actual_count does not match planned count $expected_count plus builder digests" >&2
    echo "planned artifacts and digests:" >&2
    while IFS= read -r artifact; do
        [ -n "$artifact" ] || continue
        printf '%s\n%s.sha256\n' "$artifact" "$artifact"
    done <<<"$planned" | sort >&2
    echo "downloaded files:" >&2
    printf '%s\n' "${actual[@]+"${actual[@]}"}" >&2
    exit 1
fi
[ "$missing" -eq 0 ] || exit 1

# The artifact service is transport, not evidence. Every downloaded binary
# must reproduce the digest its builder wrote beside it in the same upload;
# only then may the sidecars leave the publication set. Validating only the
# post-download bytes would fingerprint transfer corruption as if it were
# the build, because nothing else in this job can see the builder's file.
digest_failed=0
while IFS= read -r artifact; do
    [ -n "$artifact" ] || continue
    digest_file="$dist/$artifact.sha256"
    line_count=$(wc -l < "$digest_file" | tr -d ' ')
    IFS= read -r digest_line < "$digest_file" || digest_line=
    recorded_hash=${digest_line%% *}
    recorded_name=$(printf '%s\n' "$digest_line" | awk '{print $2}')
    field_count=$(printf '%s\n' "$digest_line" | awk '{print NF}')
    valid_shape=1
    [ "$line_count" -eq 1 ] || valid_shape=0
    [ "$field_count" -eq 2 ] || valid_shape=0
    [ "$digest_line" = "$recorded_hash  $recorded_name" ] || valid_shape=0
    [ "${#recorded_hash}" -eq 64 ] || valid_shape=0
    case "$recorded_hash" in
        *[!0-9a-f]*) valid_shape=0 ;;
    esac
    if [ "$valid_shape" -ne 1 ] || [ "$recorded_name" != "$artifact" ]; then
        echo "builder digest $digest_file is malformed or bound to another artifact" >&2
        digest_failed=1
        continue
    fi
    actual_hash=$(hash_of "$dist/$artifact")
    if [ "$actual_hash" != "$recorded_hash" ]; then
        echo "$artifact sha256 $actual_hash does not match builder digest $recorded_hash" >&2
        digest_failed=1
    fi
done <<<"$planned"
[ "$digest_failed" -eq 0 ] || exit 1
while IFS= read -r artifact; do
    [ -n "$artifact" ] || continue
    rm "$dist/$artifact.sha256"
done <<<"$planned"

# The artifact round-trip does not preserve executable bits.
find "$dist" -maxdepth 1 -type f -exec chmod +x {} +
for file in "$dist"/*; do
    case "$file" in
        *-macos-arm64) platform=macos-arm64 ;;
        *-linux-x86_64) platform=linux-x86_64 ;;
        *-linux-aarch64) platform=linux-aarch64 ;;
        *) echo "$file: artifact name carries no known platform" >&2
           exit 1 ;;
    esac
    bash "$scripts/validate_binary.sh" "$file" "$platform"
    case "$platform" in
        linux-*)
            # The release job runs on Ubuntu, so the Linux runtime closure is
            # inspectable here as well as on the builder. macOS dependency
            # inspection requires otool on the macOS builder; its pre-upload
            # validation there is the artifact's platform-runtime evidence.
            bash "$scripts/validate_runtime_dependencies.sh" "$file" "$platform"
            ;;
    esac
done

if command -v sha256sum >/dev/null 2>&1; then
    (cd "$dist" && sha256sum ./* > checksums.txt)
else
    (cd "$dist" && shasum -a 256 ./* > checksums.txt)
fi
cat "$dist/checksums.txt"

echo "artifact set exactly matches the $expected_count planned binaries"
