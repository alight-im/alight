#!/bin/bash
# Prove a release product builds reproducibly: remove any pre-existing build
# directory, build it release-mode, hash the binary, delete the build
# directory again, rebuild it from scratch in the same checkout and compare
# hashes. A tagged release is a promise that anyone can rebuild the artifact
# from its commit, and that promise is empty when the build embeds timestamps,
# object ordering or other nondeterminism nobody checked — so a release whose
# two clean builds differ is refused here rather than after publication.
#
# Usage: verify_reproducible_build.sh <package-path> <product>
set -euo pipefail

if [ "$#" -ne 2 ]; then
    echo "usage: verify_reproducible_build.sh <package-path> <product>" >&2
    exit 2
fi
package=$1
product=$2

if [ ! -f "$package/Package.swift" ]; then
    echo "$package has no Package.swift in this checkout" >&2
    exit 1
fi

if command -v sha256sum >/dev/null 2>&1; then
    hash_of() { sha256sum "$1" | awk '{print $1}'; }
else
    hash_of() { shasum -a 256 "$1" | awk '{print $1}'; }
fi

# The workflow never overrides the scratch path, so the build directory is
# the package's own .build. Remove anything a persistent runner or earlier
# job left behind: comparing an incremental first build against a clean
# second one would not prove either scratch build was reproducible.
scratch="$package/.build"
if [ -d "$scratch" ]; then
    echo "removing pre-existing $scratch so the first pass is a scratch build"
    rm -rf "$scratch"
fi

echo "building $product (first pass, from scratch)"
(cd "$package" && swift build -c release --product "$product")
binpath=$(cd "$package" && swift build -c release --show-bin-path)
bin="$binpath/$product"
[ -f "$bin" ] || { echo "no release binary produced" >&2; exit 1; }
first=$(hash_of "$bin")

# Refuse to continue rather than fall back to an incremental rebuild, which
# would compare a binary against itself and pass any amount of nondeterminism.
if [ ! -d "$scratch" ]; then
    echo "$scratch is missing; cannot prove a clean rebuild" >&2
    exit 1
fi
rm -rf "$scratch"

echo "building $product (second pass, from scratch)"
(cd "$package" && swift build -c release --product "$product")
binpath=$(cd "$package" && swift build -c release --show-bin-path)
bin="$binpath/$product"
[ -f "$bin" ] || { echo "clean rebuild produced no binary" >&2; exit 1; }
second=$(hash_of "$bin")

if [ "$first" != "$second" ]; then
    echo "$product is not reproducible: first build sha256 $first, clean rebuild sha256 $second" >&2
    echo "a tagged release must rebuild byte-identically from its commit; remove the nondeterminism at its source rather than bypassing this check" >&2
    exit 1
fi

echo "$product is reproducible: sha256 $first across two scratch builds"
