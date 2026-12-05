#!/bin/bash
# Run one release-validation filter in release configuration and prove it
# executed tests. Debug-only evidence cannot speak for the optimized artifact
# the release builders publish: conditional compilation, assertions and
# optimizer-visible behavior all change with the build configuration. SwiftPM
# can exit zero for a filter that matched nothing, so compilation plus a zero
# exit is not release evidence either. This understands both Swift Testing's
# run summary and XCTest's aggregate summary, and rejects skipped or
# cancelled tests —
# including a disabled suite, whose skip event does not name an individual
# test — known issues, or warning-severity issues that Swift Testing does
# not make a failing exit status: a release validation is green only when
# every selected assertion ran cleanly. Swift Testing's console output is
# forced into its portable, uncoloured, non-SF-symbol form because release
# evidence cannot depend on whether a runner inherited a terminal, colour or
# font capability.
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
# The console transcript is evidence, so its shape must be controlled rather
# than inherited from the runner. NO_COLOR and TERM=dumb keep colour escapes
# out even when SwiftPM connects the test process through a pipe it treats as
# terminal-capable; SWT_SF_SYMBOLS_ENABLED keeps macOS from replacing the
# portable status symbols with private-use font glyphs; and the experimental
# console recorder stays off even if a runner image enables it globally.
(cd "$package" && env NO_COLOR=1 TERM=dumb \
    SWT_SF_SYMBOLS_ENABLED=0 SWT_ENABLE_EXPERIMENTAL_CONSOLE_OUTPUT=0 \
    swift test -c release --filter "$filter") >"$log" 2>&1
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
    # In the portable Swift Testing console the heavy rightwards arrow is the
    # skip symbol for every skip-shaped event: an individually disabled test,
    # a disabled suite and a cancelled test alike. Requiring the word
    # "skipped" after "Test" would miss the suite and cancellation forms.
    index($0, "➜ ") == 1 { skipped = 1 }
    index($0, "Test Case") && index($0, " skipped") { skipped = 1 }
    # The heavy horizontal line is likewise the pass-with-known-issue symbol.
    # It appears on the test or suite result and on the run summary; any one
    # of them is enough to make the run release-ineligible.
    index($0, "━ ") == 1 { known = 1 }
    # Warning-severity issues do not make Swift Testing exit nonzero, but they
    # are still recorded issues rather than clean release evidence.
    index($0, " recorded a warning") { warning = 1 }
    END {
        counted = saw_testing || xctest >= 0
        total = counted ? testing + (xctest > 0 ? xctest : 0) : 0
        printf "%d %d %d %d %d\n", total, skipped, known, warning, counted
    }
' "$log")
read -r count skipped known warning counted <<<"$evidence"

if [ "$skipped" -ne 0 ]; then
    echo "release validation '$filter' skipped or cancelled selected tests or suites" >&2
    exit 1
fi
if [ "$known" -ne 0 ]; then
    echo "release validation '$filter' recorded a known issue" >&2
    exit 1
fi
if [ "$warning" -ne 0 ]; then
    echo "release validation '$filter' recorded a warning issue" >&2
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
