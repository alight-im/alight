#!/bin/bash
# Prepare the stored release notes for one package release.
#
# Most packages carry their notes in <package>/RELEASE.md. Tarwin packages do
# not: their single release record is the train section for the tag's version
# in tessera-packages/tarwin/TARWIN-CHANGES.md. A Tarwin release without that
# section is not ready to publish, so this script fails rather than falling
# back to generated notes. The GitHub release cites the section at the exact
# released commit instead of duplicating hundreds of kilobytes of train notes
# into a second release record.
#
# Usage: prepare_release_notes.sh <package-path> <tag> <output-file>
#              <source-root-url>
# <source-root-url> is the repository's blob URL at the released commit, with
# no trailing slash. Exit status 0 means the notes decision succeeded; the
# output file exists when stored notes were found and does not when generated
# notes may be used. Anything unable to make that decision is an error.
set -euo pipefail

if [ "$#" -ne 4 ]; then
    echo "usage: prepare_release_notes.sh <package-path> <tag> <output-file> <source-root-url>" >&2
    exit 2
fi
package=$1
tag=$2
output=$3
source_root=$4

case "$package" in
    tessera-packages/tarwin/*)
        changes=tessera-packages/tarwin/TARWIN-CHANGES.md
        if [ ! -f "$changes" ]; then
            echo "$changes is missing from this checkout" >&2
            exit 1
        fi
        if [ -z "$source_root" ]; then
            echo "a Tarwin release note needs the released commit's source URL" >&2
            exit 1
        fi
        shape='-([0-9]+\.[0-9]+(\.[0-9]+)?)(-[A-Za-z0-9.]+)?$'
        if [[ ! $tag =~ $shape ]]; then
            echo "tag '$tag' carries no numeric release version" >&2
            exit 1
        fi
        version=${BASH_REMATCH[1]}
        heading=$(awk -v section="## $version" '
            function heading_matches(line) {
                return line == section ||
                    substr(line, 1, length(section) + 1) == section " "
            }
            heading_matches($0) { print; exit }
        ' "$changes")
        if [ -z "$heading" ]; then
            echo "$changes has no train section '$version' for tag $tag" >&2
            exit 1
        fi
        if ! awk -v section="## $version" '
            function heading_matches(line) {
                return line == section ||
                    substr(line, 1, length(section) + 1) == section " "
            }
            heading_matches($0) { in_section = 1; next }
            in_section && /^## / { exit }
            in_section && $0 ~ /[^[:space:]]/ { content = 1 }
            END { if (!content) exit 1 }
        ' "$changes"; then
            echo "$changes train section '$version' is empty" >&2
            exit 1
        fi
        heading_text=${heading#'## '}
        anchor=$(printf '%s' "$heading_text" \
            | tr '[:upper:]' '[:lower:]' \
            | sed -E 's/[^a-z0-9 _-]//g; s/[[:space:]]/-/g')
        {
            printf '# Tarwin %s\n\n' "$version"
            printf 'The release record for this train is the '
            printf '[`## %s` section of `tessera-packages/tarwin/TARWIN-CHANGES.md`]' "$version"
            printf '(%s/tessera-packages/tarwin/TARWIN-CHANGES.md#%s).\n' \
                "$source_root" "$anchor"
        } > "$output"
        echo "prepared Tarwin train $version release notes"
        ;;
    *)
        notes="$package/RELEASE.md"
        if [ ! -f "$notes" ]; then
            echo "$package has no stored RELEASE.md; generated notes may be used"
            exit 0
        fi
        cp "$notes" "$output"
        echo "prepared stored release notes from $notes"
        ;;
esac
