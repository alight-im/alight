#!/bin/bash
# Run one release-validation filter and prove it executed tests. SwiftPM can
# exit zero for a filter that matched nothing, so compilation plus a zero exit
# is not release evidence. This understands both Swift Testing's run summary
# and XCTest's aggregate summary, and rejects skipped tests or known issues:
# a release validation is green only when every selected assertion ran.
#
# Usage: run_release_validation.sh <package-path> <swift-test-filter>
set -euo pipefail

if [ "$#" -ne 2 ]; then
    echo "usage: run_release_validation.sh <package-path> <swift-test-filter>" >&2
    exit 2
fi
package=$1
filter=$2
if [ ! -f "$package/Package.swift" ]; then
    echo "$package has no Package.swift in this checkout" >&2
    exit 1
fi

log=$(mktemp "${TMPDIR:-/tmp}/tarwin-release-validation.XXXXXX")
trap 'rm -f "$log"' EXIT

set +e
(cd "$package" && swift test --filter "$filter") >"$log" 2>&1
status=$?
set -e
cat "$log"
if [ "$status" -ne 0 ]; then
    echo "release validation '$filter' failed with exit status $status" >&2
    exit "$status"
fi

evidence=$(awk '
    BEGIN { xctest = -1 }
    function decimal_prefix(text, digits) {
        digits = text
        sub(/[^0-9].*$/, "", digits)
        if (digits == "") return -1
        return digits + 0
    }
    index($0, "✔ Test run with ") == 1 ||
        index($0, "━ Test run with ") == 1 {
        rest = $0
        sub(/^[^ ]+ Test run with /, "", rest)
        value = decimal_prefix(rest)
        if (value >= 0) {
            testing += value
            saw_testing = 1
        }
    }
    index($0, "\t Executed ") == 1 {
        rest = $0
        sub(/^\t Executed /, "", rest)
        value = decimal_prefix(rest)
        if (value >= 0) xctest = value
    }
    index($0, "➜ Test ") == 1 && index($0, " skipped") { skipped = 1 }
    index($0, "Test Case") && index($0, " skipped") { skipped = 1 }
    index($0, "━ Test ") == 1 && index($0, " known issue") { known = 1 }
    END {
        counted = saw_testing || xctest >= 0
        total = counted ? testing + (xctest > 0 ? xctest : 0) : 0
        printf "%d %d %d %d\n", total, skipped, known, counted
    }
' "$log")
read -r count skipped known counted <<<"$evidence"

if [ "$skipped" -ne 0 ]; then
    echo "release validation '$filter' skipped at least one selected test" >&2
    exit 1
fi
if [ "$known" -ne 0 ]; then
    echo "release validation '$filter' recorded a known issue" >&2
    exit 1
fi
if [ "$counted" -eq 0 ]; then
    echo "release validation '$filter' printed no test-count summary" >&2
    exit 1
fi
if [ "$count" -eq 0 ]; then
    echo "release validation '$filter' matched zero tests" >&2
    exit 1
fi

echo "release validation '$filter' executed $count tests"
