#!/bin/bash
# Validate the downloaded release artifact set against the exact set the
# plan promised, then checksum it. A missing artifact means a build leg
# silently produced nothing; an unexpected one means the release would
# publish something nobody planned or validated. Either is refused here
# rather than published. Every artifact is then re-validated for object
# format and machine architecture — the artifact round-trip does not
# preserve executable bits and proves nothing about content — and Linux
# artifacts are revalidated for a portable runtime dependency closure before
# the set gains a checksums.txt so downloads can be verified.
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
    if [ ! -f "$dist/$artifact" ]; then
        echo "missing planned artifact $dist/$artifact" >&2
        missing=1
    fi
done <<<"$planned"

# nullglob keeps an empty download directory empty: without it the glob
# survives as a literal '*' and the count below mistakes it for a file.
shopt -s nullglob
actual=()
for file in "$dist"/*; do
    actual+=("$(basename "$file")")
done
actual_count=${#actual[@]}
if [ "$actual_count" -ne "$expected_count" ]; then
    echo "artifact count $actual_count does not match planned count $expected_count" >&2
    echo "planned artifacts:" >&2
    printf '%s\n' "$planned" | sort >&2
    echo "downloaded artifacts:" >&2
    printf '%s\n' "${actual[@]+"${actual[@]}"}" >&2
    exit 1
fi
[ "$missing" -eq 0 ] || exit 1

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
