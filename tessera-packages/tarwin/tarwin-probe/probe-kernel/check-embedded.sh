#!/bin/sh
# Build and run the portable freestanding compile gate for the complete
# production probe composition. Both the host-tool build and every embedded
# compiler invocation it makes pass through the machine-wide Swift queue; a
# host without that queue has missing harness equipment rather than evidence
# about the modules.
set -eu

root=$(CDPATH= cd -- "$(dirname -- "$0")/../.." && pwd)
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT

. "$root/conformance/swiftq.sh"

tarwin_conformance_swiftq swift build \
    --package-path "$root/tarwin-probe/probe-kernel/embedded-check" \
    --configuration release \
    --scratch-path "$out/build" \
    -j 1

tool="$out/build/Products/Release/tarwin-probe-embedded-check"
if [ ! -x "$tool" ]; then
    echo "tarwin-probe-embedded-check was not produced" >&2
    exit 1
fi

TARWIN_SWIFTQ=${TARWIN_SWIFTQ:-swiftq} "$tool"
