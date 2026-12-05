#!/bin/bash
# Prove a release product builds reproducibly: export the commit into two
# independent partial checkouts, build it release-mode from scratch in each
# and compare the binary hashes. Building twice in one directory cannot catch
# compiler or build-system output that embeds the checkout path, and copying
# the original working tree can silently carry untracked state. The two builds
# also run under deliberately different user-facing environments: identical
# homes, user names, locales and timezones would let an embedded host detail
# hash identically in both passes even though a rebuild elsewhere diverges.
# A tagged release promises that anyone can rebuild the artifact from its
# commit, and that promise is empty when the build embeds paths, host details,
# timestamps, object ordering or other nondeterminism nobody checked — so a
# release whose two independent builds differ is refused here rather than
# after publication.
#
# Usage: verify_reproducible_build.sh <package-path> <product> [output-file]
# RELEASE_PATHS must carry the package and its local dependency closure, one
# checkout-relative path per line. The verified binary is copied to output-file
# when one is given.
set -euo pipefail

if [ "$#" -lt 2 ] || [ "$#" -gt 3 ]; then
    echo "usage: verify_reproducible_build.sh <package-path> <product> [output-file]" >&2
    exit 2
fi
package=$1
product=$2
output=${3:-}

# Validate the path's shape before touching the filesystem with it: a
# malformed invocation must be refused as a usage error whether or not the
# path happens to resolve, and nothing outside the checkout is even stat'ed.
if [[ $package == /* || $package =~ (^|/)\.\.(/|$) ]]; then
    echo "package path must be a relative path inside the checkout" >&2
    exit 2
fi

if [ ! -f "$package/Package.swift" ]; then
    echo "$package has no Package.swift in this checkout" >&2
    exit 1
fi

if command -v sha256sum >/dev/null 2>&1; then
    hash_of() { sha256sum "$1" | awk '{print $1}'; }
else
    hash_of() { shasum -a 256 "$1" | awk '{print $1}'; }
fi

repo_root=$(git rev-parse --show-toplevel 2>/dev/null) || {
    echo "reproducible release builds require a git checkout" >&2
    exit 1
}
commit=$(git rev-parse HEAD) || {
    echo "could not resolve the checkout's commit" >&2
    exit 1
}

if [ -z "${RELEASE_PATHS:-}" ]; then
    echo "RELEASE_PATHS must list the package and its local dependency closure" >&2
    exit 2
fi
release_paths=()
package_listed=0
while IFS= read -r path; do
    [ -n "$path" ] || continue
    if [[ $path == /* || $path =~ (^|/)\.\.(/|$) ]]; then
        echo "RELEASE_PATHS entry '$path' is not a relative checkout path" >&2
        exit 2
    fi
    [ "$path" = "$package" ] && package_listed=1
    release_paths+=("$path")
done <<<"$RELEASE_PATHS"
if [ "$package_listed" -ne 1 ]; then
    echo "RELEASE_PATHS does not include the release package $package" >&2
    exit 2
fi

work=$(mktemp -d "${TMPDIR:-/tmp}/tarwin-reproducible-build.XXXXXX")
trap 'rm -rf "$work"' EXIT

# Remove linker-generated nondeterminism at its source rather than weakening
# the comparison. Debug-symbol entries record object file paths, which are
# different by construction in the two independent exports; stripping them at
# link time also keeps machine-local checkout paths out of the published
# artifact. The macOS linker otherwise adds a fresh random LC_UUID to every
# link, so even bit-identical code and data would hash differently there.
linker_args=(-Xlinker -S)
if [ "$(uname -s)" = Darwin ]; then
    linker_args+=(-Xlinker -no_uuid)
fi

built_hash=
built_binary=
build_in_export() {
    tree=$1
    variant=$2
    mkdir -p "$tree" "$tree/home" "$tree/tmp"
    # Export exactly HEAD rather than copying the working tree. Publication is
    # a property of the tagged commit; untracked files, runner leftovers and
    # pre-existing .build directories must have no way into either pass. Only
    # the package's dependency closure is exported: the mirror also carries
    # large operating-system payload trees a Swift host tool never reads.
    git -C "$repo_root" archive "$commit" -- "${release_paths[@]}" \
        | tar -x -C "$tree"
    [ -f "$tree/$package/Package.swift" ] || {
        echo "$tree/$package has no Package.swift in the exported commit" >&2
        exit 1
    }

    # The export paths already differ, but that alone cannot catch output that
    # embeds a machine detail constant across both passes. Give each pass its
    # own home and temporary directory and vary the user-facing environment
    # that build tools most often bake into artifacts. HOME and TMPDIR are
    # real directories inside the export; the other values are data passed to
    # the compiler process rather than host state it can read back unchanged.
    case "$variant" in
        first)
            locale_name=C
            timezone=UTC0
            ;;
        *)
            locale_name=POSIX
            timezone=PST8PDT
            ;;
    esac
    build_environment=(
        "HOME=$tree/home"
        "TMPDIR=$tree/tmp"
        "USER=tarwin-release-$variant"
        "LOGNAME=tarwin-release-$variant"
        "LANG=$locale_name"
        "LC_ALL=$locale_name"
        "TZ=$timezone"
    )

    (cd "$tree/$package" && env "${build_environment[@]}" \
        swift build -c release --product "$product" "${linker_args[@]}")
    binpath=$(cd "$tree/$package" && env "${build_environment[@]}" \
        swift build -c release --show-bin-path)
    bin="$binpath/$product"
    [ -f "$bin" ] || { echo "no release binary produced" >&2; exit 1; }
    built_hash=$(hash_of "$bin")
    built_binary=$bin
}

echo "building $product from $commit (first independent export)"
first_tree="$work/first"
build_in_export "$first_tree" first
first=$built_hash

echo "building $product from $commit (second independent export)"
second_tree="$work/second"
build_in_export "$second_tree" second
second=$built_hash
second_bin=$built_binary

if [ "$first" != "$second" ]; then
    echo "$product is not reproducible: first independent build sha256 $first, second sha256 $second" >&2
    echo "a tagged release must rebuild byte-identically from its commit; remove the nondeterminism at its source rather than bypassing this check" >&2
    exit 1
fi

if [ -n "$output" ]; then
    mkdir -p "$(dirname "$output")"
    cp "$second_bin" "$output"
fi

echo "$product is reproducible: sha256 $first across two independent exports"
