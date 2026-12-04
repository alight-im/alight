#!/bin/bash
# Prove a release product builds reproducibly: export the commit into two
# independent partial checkouts, build it release-mode from scratch in each
# and compare the binary hashes. Building twice in one directory cannot catch
# compiler or build-system output that embeds the checkout path, and copying
# the original working tree can silently carry untracked state. Extraction
# materialises every committed blob byte-exactly rather than using git archive:
# archive extraction applies text/eol conversion, export-substitution and
# export-ignore, any of which would make the release proof measure
# transformed or incomplete source instead of the bytes the tag actually
# carries. The two builds run in scrubbed environments under deliberately
# different user-facing state:
# identical homes, user names, locales and timezones — or uncontrolled CI and
# runner variables inherited by both passes — would let an embedded host
# detail hash identically in both passes even though a rebuild elsewhere
# diverges. Source-file modification times are deliberately varied between
# the exports as well, in the deterministic reverse order of the commit's
# canonical object listing: without that perturbation a build that embeds
# file mtimes, newest-input selection or input ordering can pass CI while
# diverging for anyone who checks the tag out normally. Timestamp-aware
# tools receive the commit time through
# SOURCE_DATE_EPOCH, so reproducibility means rebuilding the commit, not
# freezing whenever CI happened to run.
#
# A tagged release promises that anyone can rebuild the artifact from its
# commit, and that promise is empty when the build embeds paths, host details,
# timestamps, object ordering or other nondeterminism nobody checked — so a
# release whose two independent builds differ is refused here rather than
# after publication. Symbolic links and submodule entries are refused before
# extraction too: a link can point at runner state outside the tagged export,
# while a submodule does not carry its source bytes in the commit being
# released.
#
# Usage: verify_reproducible_build.sh <package-path> <product> [output-file]
# RELEASE_PATHS must carry the package, its local dependency closure and any
# vetted build-plugin input files, one checkout-relative path per line.
# The verified binary is copied to output-file when one is given, beside a
# `<output-file>.sha256` builder digest binding the exact staged bytes to
# their artifact name for validation after the artifact round-trip.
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
source_date_epoch=$(git show -s --format=%ct "$commit") || {
    echo "could not resolve the checkout's commit time" >&2
    exit 1
}
case "$source_date_epoch" in
    ''|*[!0-9]*)
        echo "checkout commit time '$source_date_epoch' is not a Unix timestamp" >&2
        exit 1
        ;;
esac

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

# Inspect the committed object types before extraction materialises them.
# Git carries symbolic links as blobs and submodules as commit entries:
# either can make SwiftPM read source outside the tagged export even though
# every path in RELEASE_PATHS itself is safely checkout-relative. Only
# regular file blobs may enter the reproducibility proof.
export_objects=$(GIT_LITERAL_PATHSPECS=1 git -C "$repo_root" \
    ls-tree -r "$commit" -- "${release_paths[@]}") || {
    echo "could not inspect the tagged export's object types" >&2
    exit 1
}
if ! printf '%s\n' "$export_objects" | awk '
    NF == 0 { next }
    $1 !~ /^100[0-7][0-7][0-7]$/ || $2 != "blob" {
        print "release export carries a non-regular object: " $0
        bad = 1
    }
    END { exit bad }
' >&2; then
    echo "symbolic links, submodules and other non-regular objects cannot" \
        "be rebuilt from the tagged commit alone" >&2
    exit 1
fi

# Materialise one export byte-exactly from the object database. git archive is
# not a suitable extraction primitive here: it applies text/eol conversion,
# export-substitution and export-ignore, so what enters the build can differ
# from the blob bytes or file set carried by the tag. ls-tree's NUL-delimited
# form keeps whitespace in filenames as data, while cat-file writes each blob
# without a smudge filter or line-ending conversion. One cat-file invocation
# per file is deliberately simple; the release closures are small beside the
# compile whose inputs they protect, and correctness of those inputs is the
# release proof itself.
# Convert a nonnegative Unix timestamp to the portable UTC spelling
# `touch -t` accepts. Neither GNU nor BSD date has a portable epoch-input
# flag, while spawning one date or awk process per source file would make
# extraction itself measurable beside the compile it protects. The civil
# calendar conversion is exact integer arithmetic for the positive epochs
# used here.
# 2000-01-01 UTC keeps the controlled inputs far in the past: whether the
# build happens before or after the bytes were checked out cannot decide the
# ordering being measured.
mtime_epoch_base=946684800
# Two-second spacing keeps every input distinct even on a filesystem whose
# modification-time granularity is coarser than one second.
mtime_stride=2

touch_timestamp() {
    local epoch=$1 days seconds z era day_of_era year_of_era year day_of_year
    local month_prime day month hour minute second
    days=$((epoch / 86400))
    seconds=$((epoch - days * 86400))
    z=$((days + 719468))
    era=$((z / 146097))
    day_of_era=$((z - era * 146097))
    year_of_era=$(((day_of_era - day_of_era / 1460 +
        day_of_era / 36524 - day_of_era / 146096) / 365))
    year=$((year_of_era + era * 400))
    day_of_year=$((day_of_era -
        (365 * year_of_era + year_of_era / 4 - year_of_era / 100)))
    month_prime=$(((5 * day_of_year + 2) / 153))
    day=$((day_of_year - (153 * month_prime + 2) / 5 + 1))
    if [ "$month_prime" -lt 10 ]; then
        month=$((month_prime + 3))
    else
        month=$((month_prime - 9))
    fi
    if [ "$month" -le 2 ]; then
        year=$((year + 1))
    fi
    hour=$((seconds / 3600))
    minute=$(((seconds % 3600) / 60))
    second=$((seconds % 60))
    printf -v touch_stamp '%04d%02d%02d%02d%02d.%02d' \
        "$year" "$month" "$day" "$hour" "$minute" "$second"
}

extract_export_objects() {
    tree=$1
    variant=$2
    object_listing=$(mktemp "$work/export-objects.XXXXXX")
    if ! GIT_LITERAL_PATHSPECS=1 git -C "$repo_root" \
        ls-tree -r -z "$commit" -- "${release_paths[@]}" > "$object_listing"; then
        rm -f "$object_listing"
        echo "could not enumerate the tagged export's objects" >&2
        exit 1
    fi
    object_count=$(tr -cd '\000' < "$object_listing" | wc -c | tr -d ' ')
    case "$object_count" in
        ''|*[!0-9]*)
            rm -f "$object_listing"
            echo "could not count the tagged export's objects" >&2
            exit 1
            ;;
    esac
    previous_umask=$(umask)
    umask 022
    last_parent=
    object_index=0
    while IFS= read -r -d '' record; do
        metadata=${record%%$'\t'*}
        relative=${record#*$'\t'}
        mode=${metadata%% *}
        remainder=${metadata#* }
        object_type=${remainder%% *}
        object_id=${remainder#* }

        if [ -z "$relative" ] || [[ $relative == /* ]] ||
            [[ $relative =~ (^|/)\.(/|$) ]] ||
            [[ $relative =~ (^|/)\.\.(/|$) ]]; then
            echo "release export carries an unsafe path" >&2
            exit 1
        fi
        case "$mode" in
            100[0-7][0-7][0-7]) ;;
            *)
                echo "release export carries unexpected mode $mode" >&2
                exit 1
                ;;
        esac
        if [ "$object_type" != blob ]; then
            echo "release export carries non-blob object at $relative" >&2
            exit 1
        fi
        case "$object_id" in
            ''|*[!0-9a-f]*)
                echo "release export carries malformed object id for $relative" >&2
                exit 1
                ;;
        esac

        destination=$tree/$relative
        parent=${destination%/*}
        if [ "$parent" != "$last_parent" ]; then
            if ! mkdir -p "$parent"; then
                echo "could not create export directory for $relative" >&2
                exit 1
            fi
            last_parent=$parent
        fi
        if ! git -C "$repo_root" cat-file blob "$object_id" > "$destination"; then
            echo "could not extract committed blob for $relative" >&2
            exit 1
        fi
        if [ "$mode" = 100755 ]; then
            chmod 755 "$destination"
        fi

        # Git's recursive tree listing is deterministic for one commit and
        # path set. Use that canonical order itself as the controlled input
        # ordering dimension: the first export's mtimes ascend with it, the
        # second's descend. This is not a random perturbation whose ordering
        # merely probably changes — every pairwise input order is inverted,
        # so newest-input selection and ordering-sensitive collation are
        # measured as reproducibility inputs just as embedded timestamps are.
        case "$variant" in
            first)
                mtime_epoch=$((mtime_epoch_base +
                    mtime_stride * object_index))
                ;;
            *)
                mtime_epoch=$((mtime_epoch_base + mtime_stride *
                    (2 * object_count - 1 - object_index)))
                ;;
        esac
        touch_timestamp "$mtime_epoch"
        if ! TZ=UTC0 touch -t "$touch_stamp" "$destination"; then
            echo "could not perturb the input timestamp for $relative" >&2
            exit 1
        fi
        object_index=$((object_index + 1))
    done < "$object_listing"

    # Creating the files above necessarily changes their containing
    # directories at extraction time. Pin those directory timestamps after
    # the content is complete as well; they carry no ordering information in
    # git, so each export uses one deterministic endpoint outside its file
    # sequence rather than leaving whatever time the host happened to reach.
    case "$variant" in
        first)
            directory_epoch=$((mtime_epoch_base - mtime_stride))
            ;;
        *)
            directory_epoch=$((mtime_epoch_base +
                2 * mtime_stride * object_count))
            ;;
    esac
    while IFS= read -r -d '' directory; do
        touch_timestamp "$directory_epoch"
        if ! TZ=UTC0 touch -t "$touch_stamp" "$directory"; then
            echo "could not perturb export directory timestamps" >&2
            exit 1
        fi
    done < <(find "$tree" -depth -type d -print0)
    umask "$previous_umask"
    rm -f "$object_listing"
}

work=$(mktemp -d "${TMPDIR:-/tmp}/tarwin-reproducible-build.XXXXXX")
trap 'rm -rf "$work"' EXIT

# Remove linker-generated nondeterminism at its source rather than weakening
# the comparison. Debug-symbol entries record object file paths, which are
# different by construction in the two independent exports; stripping them at
# link time also keeps machine-local checkout paths out of the published
# artifact. The macOS linker otherwise adds a fresh random LC_UUID to every
# link, so even bit-identical code and data would hash differently there.
linker_args=(-Xlinker -S)
build_args=()
if [ "$(uname -s)" = Darwin ]; then
    linker_args+=(-Xlinker -no_uuid)
elif [ "$(uname -s)" = Linux ]; then
    # A Linux machine does not carry the Swift release container's private
    # standard-library installation merely because it can run a downloaded
    # command-line tool. Link that standard library statically into the
    # artifact being verified and published rather than making the download
    # depend on a machine-local toolchain installation.
    build_args+=(--static-swift-stdlib)
fi

built_hash=
built_binary=
build_in_export() {
    tree=$1
    variant=$2
    mkdir -p "$tree" "$tree/home" "$tree/tmp" "$tree/path-padding"
    # Export exactly HEAD rather than copying the working tree. Publication is
    # a property of the tagged commit; untracked files, runner leftovers and
    # pre-existing .build directories must have no way into either pass. Only
    # the package's dependency closure is exported: the mirror also carries
    # large operating-system payload trees a Swift host tool never reads.
    extract_export_objects "$tree" "$variant"
    [ -f "$tree/$package/Package.swift" ] || {
        echo "$tree/$package has no Package.swift in the exported commit" >&2
        exit 1
    }

    # The export paths already differ, but that alone cannot catch output
    # that embeds a machine detail constant across both passes. Give each
    # pass its own home and temporary directory, vary the user-facing state
    # build tools most often bake into artifacts and scrub every other
    # variable instead of inheriting the runner's environment. PATH keeps the
    # host's tool lookup entries because it is how the compiler and linker are
    # found, but gains an export-specific empty directory: a tool that embeds
    # even that inherited search list cannot hash identically in both passes.
    # HOME and TMPDIR are real directories inside the export.
    # SOURCE_DATE_EPOCH is pinned to the commit timestamp in both passes,
    # while ZERO_AR_DATE asks archivers to omit their own timestamps when a
    # product links through an archive.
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
        "PATH=$tree/path-padding:$PATH"
        "HOME=$tree/home"
        "TMPDIR=$tree/tmp"
        "USER=tarwin-release-$variant"
        "LOGNAME=tarwin-release-$variant"
        "LANG=$locale_name"
        "LC_ALL=$locale_name"
        "TZ=$timezone"
        "SOURCE_DATE_EPOCH=$source_date_epoch"
        "ZERO_AR_DATE=1"
    )

    (cd "$tree/$package" && env -i "${build_environment[@]}" \
        swift build -c release --product "$product" \
        ${build_args[@]+"${build_args[@]}"} "${linker_args[@]}")
    binpath=$(cd "$tree/$package" && env -i "${build_environment[@]}" \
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
    # Bind the artifact service round-trip to the exact bytes this builder
    # produced. The release job cannot see the builder's file, but it can
    # require this name-bound digest beside the downloaded artifact before
    # publication; a checksum generated only after download would merely
    # fingerprint whatever the transfer delivered.
    staged_hash=$(hash_of "$output")
    if [ "$staged_hash" != "$first" ]; then
        echo "staged copy of $product does not reproduce the verified build" >&2
        exit 1
    fi
    printf '%s  %s\n' "$staged_hash" "$(basename "$output")" > "$output.sha256"
fi

echo "$product is reproducible: sha256 $first across two independent exports"
