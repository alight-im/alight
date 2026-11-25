#!/bin/bash
# Copy what an end-to-end run builds from onto a local file system, so that
# the whole run reads one state of the tree and nothing it reads can be taken
# away or changed under it (a Cairn workspace is a mounted file system: its
# daemon restarting unmounts it for a moment, and a sync changes it).
#
#   snapshot-tree.sh <destination>
#
# Copied: the Tarwin packages, the tessera build compositions, and every
# package those reach through a `path:` dependency in a `Package.swift`,
# followed until nothing new turns up. Each keeps its path below the
# repository root, so relative references between them hold in the copy.
# A destination that already holds a snapshot is brought up to date in place
# (files keep their modification times, so builds made from it stay valid).
# Prints the copy's `conformance/e2e` directory. Exits 2 when the tree went
# away while it was being read, or when the copy holds a file the workspace
# has not downloaded.
set -euo pipefail

here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
root=$(CDPATH= cd -- "$here/../../../.." && pwd)
destination=${1:?usage: snapshot-tree.sh <destination>}
mkdir -p "$destination"
destination=$(CDPATH= cd -- "$destination" && pwd)

gone() {
    echo "snapshot-tree.sh: the source tree went away while it was copied" >&2
    exit 2
}

# The directories to copy, relative to the root; none lies inside another.
directories=(tessera-packages/tarwin tessera-packages/tessera/build)
covered() {  # <relative directory>: already inside a directory to copy
    local known
    for known in "${directories[@]}"; do
        [[ $1 == "$known" || $1 == "$known"/* ]] && return 0
    done
    return 1
}
index=0
while ((index < ${#directories[@]})); do
    directory=${directories[index]}
    index=$((index + 1))
    [[ -d $root/$directory ]] || gone
    while IFS= read -r manifest; do
        base=$(dirname -- "$manifest")
        while IFS= read -r path; do
            [[ -f $base/$path/Package.swift ]] || continue
            dependency=$(CDPATH= cd -- "$base/$path" && pwd)
            [[ $dependency == "$root"/* ]] || continue
            dependency=${dependency#"$root"/}
            covered "$dependency" || directories+=("$dependency")
        done < <(grep -o 'path:[[:space:]]*"[^"]*"' "$manifest" | sed 's/^[^"]*"//; s/"$//')
    done < <(find "$root/$directory" -name .build -prune -o -name Package.swift -type f -print) || gone
done

# A directory found later may hold one found earlier; copy only the outermost.
outermost=()
for directory in "${directories[@]}"; do
    inside=0
    for other in "${directories[@]}"; do
        [[ $directory == "$other"/* ]] && inside=1
    done
    [[ $inside == 1 ]] || outermost+=("$directory")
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

for directory in "${outermost[@]}"; do
    mkdir -p "$destination/$directory"
    if command -v rsync >/dev/null; then
        rsync -a --delete --exclude .build "$root/$directory/" "$destination/$directory/" || gone
    else
        rm -rf "${destination:?}/$directory"
        mkdir -p "$destination/$directory"
        cp -Rp "$root/$directory/." "$destination/$directory/" || gone
        find "$destination/$directory" -name .build -type d -prune -exec rm -rf {} +
    fi
done
[[ -r $here/boundaries.tsv ]] || gone

# A file the workspace has not downloaded reads as zero bytes of its length.
# A copy holding one is not the tree, and a build from it fails for no reason
# of the tree's.
undownloaded=$(python3 - "$destination" "${outermost[@]}" <<'PYZERO'
import os
import sys

destination, directories = sys.argv[1], sys.argv[2:]
found = []
for directory in directories:
    for base, _, files in os.walk(os.path.join(destination, directory)):
        for name in files:
            path = os.path.join(base, name)
            if not os.path.isfile(path) or os.path.getsize(path) == 0:
                continue
            zero = True
            with open(path, "rb") as contents:
                while True:
                    block = contents.read(1024 * 1024)
                    if not block:
                        break
                    if any(block):
                        zero = False
                        break
            if zero:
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
