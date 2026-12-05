#!/bin/bash
# Copy what an end-to-end run builds from onto a local file system, so that
# the whole run reads one state of the tree and nothing it reads can be taken
# away or changed under it (a Cairn workspace is a mounted file system: its
# daemon restarting unmounts it for a moment, and a sync changes it).
#
#   snapshot-tree.sh <destination> [<relative path>...]
#
# With no paths, copied: the Tarwin packages, the tessera build compositions,
# and every package those reach through a `path:` dependency in a
# `Package.swift`, followed until nothing new turns up. With paths, the copy
# starts at those files or directories instead (the harness itself is always
# included) and follows the same package dependencies. Each keeps its path
# below the repository root, so relative references between them hold in the
# copy.
# A destination that already holds a snapshot is brought up to date in place
# (files keep their modification times, so builds made from it stay valid).
# Prints the copy's `conformance/e2e` directory. Exits 2 when the tree went
# away while it was being read, or when the copy holds a file the workspace
# has not downloaded.
set -euo pipefail

here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
root=$(CDPATH= cd -- "$here/../../../.." && pwd)
if (($# == 0)); then
    echo "usage: snapshot-tree.sh <destination> [<relative path>...]" >&2
    exit 2
fi
destination=$1
shift
mkdir -p "$destination"
destination=$(CDPATH= cd -- "$destination" && pwd)

gone() {
    echo "snapshot-tree.sh: the source tree went away while it was copied" >&2
    exit 2
}

# The files and directories to copy, relative to the root. Dependency
# discovery below may add directories; an explicit file seed (for a file a
# build reads outside every package it depends on) is copied as a file.
seeds=("$@")
if ((${#seeds[@]} == 0)); then
    seeds=(tessera-packages/tarwin tessera-packages/tessera/build)
else
    seeds+=(tessera-packages/tarwin/conformance/e2e tessera-packages/tarwin/conformance/swiftq.sh)
fi
entries=()
covered() {  # <relative path>: already inside a directory to copy
    local known
    for known in "${entries[@]}"; do
        [[ $1 == "$known" ]] && return 0
        [[ -d $root/$known && $1 == "$known"/* ]] && return 0
    done
    return 1
}
listed() {  # <relative path>: already queued for dependency scanning
    local known
    for known in "${entries[@]}"; do [[ $1 == "$known" ]] && return 0; done
    return 1
}
for seed in "${seeds[@]}"; do
    seed=${seed%/}
    case "$seed" in
        ""|/*|..|../*|*/..|*/../*)
            echo "snapshot-tree.sh: not a path below the repository root: $seed" >&2
            exit 2
            ;;
    esac
    [[ -e $root/$seed || -L $root/$seed ]] || {
        echo "snapshot-tree.sh: no such path in the tree: $seed" >&2
        exit 2
    }
    covered "$seed" || entries+=("$seed")
done
index=0
while ((index < ${#entries[@]})); do
    directory=${entries[index]}
    index=$((index + 1))
    [[ -e $root/$directory || -L $root/$directory ]] || gone
    [[ -d $root/$directory ]] || continue
    while IFS= read -r manifest; do
        base=$(dirname -- "$manifest")
        while IFS= read -r path; do
            [[ -f $base/$path/Package.swift ]] || continue
            dependency=$(CDPATH= cd -- "$base/$path" && pwd)
            [[ $dependency == "$root"/* ]] || continue
            dependency=${dependency#"$root"/}
            # Even when a parent directory already covers the dependency's
            # files, the dependency's own manifest still has to be scanned:
            # the parent's manifest is not a substitute for a nested package's
            # dependency closure. Entries nested in a parent are removed from
            # the copy list below, after scanning.
            listed "$dependency" || entries+=("$dependency")
        done < <(grep -o 'path:[[:space:]]*"[^"]*"' "$manifest" | sed 's/^[^"]*"//; s/"$//')
    done < <(
        if [[ -f $root/$directory/Package.swift ]]; then
            # A package's own manifest is its dependency boundary. Nested test
            # packages are copied with it, but their unrelated dependencies are
            # not part of the build merely because they sit inside it.
            printf '%s\n' "$root/$directory/Package.swift"
        else
            find "$root/$directory" -name .build -prune -o -name Package.swift -type f -print
        fi
    ) || gone
done

# A directory found later may hold an entry found earlier; copy only the
# outermost entries.
outermost=()
for entry in "${entries[@]}"; do
    inside=0
    for other in "${entries[@]}"; do
        [[ -d $root/$other && $entry == "$other"/* ]] && inside=1
    done
    [[ $inside == 1 ]] || outermost+=("$entry")
done

# What an earlier snapshot held and this one does not is removed.
if [[ -f $destination/.snapshot ]]; then
    while IFS= read -r old; do
        keep=0
        for directory in "${outermost[@]}"; do [[ $old == "$directory" ]] && keep=1; done
        [[ $keep == 1 || -z $old ]] || rm -rf "${destination:?}/$old"
    done <"$destination/.snapshot"
fi
rm -f "$destination/.snapshot"

for entry in "${outermost[@]}"; do
    if [[ -d $root/$entry ]]; then
        mkdir -p "$destination/$entry"
        if command -v rsync >/dev/null; then
            rsync -a --delete --exclude .build "$root/$entry/" "$destination/$entry/" || gone
        else
            rm -rf "${destination:?}/$entry"
            mkdir -p "$destination/$entry"
            cp -Rp "$root/$entry/." "$destination/$entry/" || gone
            find "$destination/$entry" -name .build -type d -prune -exec rm -rf {} +
        fi
    else
        mkdir -p "$(dirname -- "$destination/$entry")"
        if command -v rsync >/dev/null; then
            rsync -a "$root/$entry" "$destination/$entry" || gone
        else
            cp -Rp "$root/$entry" "$destination/$entry" || gone
        fi
    fi
done
[[ -r $here/boundaries.tsv ]] || gone

# A file the workspace has not downloaded reads as zero bytes of its length.
# A copy holding one is not the tree, and a build from it fails for no reason
# of the tree's.
undownloaded=$(python3 - "$destination" "${outermost[@]}" <<'PYZERO'
import os
import sys

destination, entries = sys.argv[1], sys.argv[2:]
found = []

def zero_file(path):
    if not os.path.isfile(path) or os.path.getsize(path) == 0:
        return False
    with open(path, "rb") as contents:
        while True:
            block = contents.read(1024 * 1024)
            if not block:
                return True
            if any(block):
                return False

for entry in entries:
    start = os.path.join(destination, entry)
    if os.path.isfile(start):
        if zero_file(start):
            found.append(start)
    else:
        for base, _, files in os.walk(start):
            for name in files:
                path = os.path.join(base, name)
                if zero_file(path):
                    found.append(path)
                    if len(found) == 5:
                        break
            if len(found) == 5:
                break
    if len(found) == 5:
        break
for path in found:
    print(path)
PYZERO
)
if [[ -n $undownloaded ]]; then
    echo "snapshot-tree.sh: files of the tree are not downloaded (they read as zero bytes):" >&2
    printf '%s\n' "$undownloaded" | sed "s|^$destination/|  |" >&2
    exit 2
fi
printf '%s\n' "${outermost[@]}" >"$destination/.snapshot"
echo "$destination/tessera-packages/tarwin/conformance/e2e"
