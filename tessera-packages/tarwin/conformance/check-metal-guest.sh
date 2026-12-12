#!/bin/sh
# Booted-guest Metal presentation validation on a Metal-capable Mac: the
# Embedded guest-driver encoder linked into the Arm, x64 and RV64 debug
# kernels, each submitting clear and blit through the private monitor relay
# to the same metal-present-check the hosted validation uses. The script
# requires positive evidence rather than exit status alone: every target's
# captured relay transcript must carry the pixel-exact pass line of both
# operations and the guest-relay device line, and no line may report the run
# NOT VERIFIED. A boot that exits zero without relaying both passes — a
# vacuous monitor, a relay that dropped an operation, a silent checker — is
# a failure here, exactly as it is in the hosted check.
set -eu
here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
. "$here/swiftq.sh"
nicecmd=$(command -v nice 2>/dev/null || true)
if [ -z "$nicecmd" ]; then
  echo "nice is required for shared build machines" >&2
  exit 2
fi
build=$(mktemp -d)
trap 'rm -rf "$build"' EXIT
trap 'exit 1' INT TERM
tarwin_conformance_compile swift build -j 2 --package-path "$here/metal-integration" --scratch-path "$build" --product metal-present-check
METAL_CHECK=$(tarwin_conformance_compile swift build --package-path "$here/metal-integration" --scratch-path "$build" --show-bin-path)/metal-present-check
export METAL_CHECK
for target in arm rv64 x64; do
  printf 'QEMU debug guest: %s\n' "$target"
  log="$build/$target.log"
  if ! tarwin_conformance_swiftq "$nicecmd" -n 10 sh "$here/../tarwin-hv/tests/StageTwoHarness/run.sh" "$target" metal >"$log" 2>&1; then
    cat "$log" >&2
    echo "QEMU debug guest $target: metal presentation run failed" >&2
    exit 1
  fi
  # Positive evidence, not merely a zero exit: both operations' pixel-exact
  # pass lines relayed through this target's boot, the guest-relay device
  # line and no verification refusal anywhere in the transcript.
  for evidence in 'Clear passed' 'Blit passed' 'QEMU debug guest and monitor relay'; do
    if ! grep -F "$evidence" "$log" >/dev/null; then
      cat "$log" >&2
      echo "QEMU debug guest $target: missing positive evidence: $evidence" >&2
      exit 1
    fi
  done
  if grep -F 'NOT VERIFIED' "$log" >/dev/null; then
    cat "$log" >&2
    echo "QEMU debug guest $target: run reported NOT VERIFIED" >&2
    exit 1
  fi
  cat "$log"
done
echo "QEMU debug guest metal validation: clear and blit pixel-exact through every booted relay"
