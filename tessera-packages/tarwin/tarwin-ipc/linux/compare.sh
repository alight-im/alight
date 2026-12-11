#!/bin/sh
# Build the round-trip verdict runner and answer the section 34.2 budgets of
# one capture directory: ten trials a workload a system, Tarwin's geometric
# mean no greater than the Linux baseline's.
#
#   sh compare.sh <capture directory>
#
# The directory layout is the one run.sh writes; see compare.swift. The
# runner is compiled from the package's own round-trip sources rather than
# reimplementing any of the gate, so the verdict is exactly the evidence
# contract the embedded compile gate holds TarwinIPCRoundTrip to. SWIFTC
# names the compiler; the build happens in a temporary directory.
set -eu

case $# in
    1) ;;
    *)
        echo "usage: sh compare.sh <capture directory>" >&2
        exit 2
        ;;
esac

here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
package=$(CDPATH= cd -- "$here/.." && pwd)
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT HUP INT TERM

# The verdict runner is one module with the round-trip library: top-level
# driver code must sit in a file literally named main.swift, so the driver
# source is copied rather than renamed in place.
cp "$here/compare.swift" "$out/main.swift"
"${SWIFTC:-swiftc}" -O -o "$out/compare" \
    "$package/Sources/TarwinIPCRoundTrip/RoundTrip.swift" \
    "$package/Sources/TarwinIPCRoundTrip/CaptureReading.swift" \
    "$out/main.swift"

"$out/compare" "$1"
