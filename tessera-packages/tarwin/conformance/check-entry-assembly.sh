#!/bin/sh
# Cross-assemble and inspect the real privileged entry assembly for every
# accepted kernel architecture.  The architecture packages own the detailed
# object boundary checks; this conformance wrapper makes their diagnostics a
# first-class host-suite entry instead of leaving them as package-local debris.
set -eu
root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)

# Keep the cross-assembler and llvm inspection tools behind the shared-machine
# priority contract.  `nice` applies to every child of each diagnostic script.
nice -n 10 sh "$root/tarwin-arch-aarch64/tests/check-entry-assembly.sh"
nice -n 10 sh "$root/tarwin-arch-x64/tests/check-entry-assembly.sh"
nice -n 10 sh "$root/tarwin-arch-rv64/tests/check-entry-assembly.sh"

echo "entry assembly: all architectures cross-assembled and link boundaries checked"
