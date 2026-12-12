#!/bin/sh
# Hosted Metal presentation validation on a Metal-capable Mac: the same
# metal-present-check the QEMU debug guests relay to, run without a guest.
# The guest-driver presentation encoder, TVMM's grant and sequence checks and
# the MosaicMetal hosted backend execute against an actual Metal command
# queue, and every pixel of both the surface and the compositor's offscreen
# output is read back and compared. This is hosted development evidence on
# the Mac's own GPU; it is not a booted guest, physical scanout or W4/W11
# acceptance. Missing Metal is a failure, never a skip.
set -eu
here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
. "$here/swiftq.sh"
if [ "$(uname -s)" != Darwin ]; then
  echo "hosted Metal presentation validation requires macOS; not run on $(uname -s)" >&2
  exit 2
fi
command -v nice >/dev/null 2>&1 || {
  echo "nice is required for shared build machines" >&2
  exit 2
}
build=$(mktemp -d)
trap 'rm -rf "$build"' EXIT
trap 'exit 1' INT TERM
tarwin_conformance_compile swift build -j 2 --package-path "$here/metal-integration" --scratch-path "$build" --product metal-present-check
checker=$(tarwin_conformance_compile swift build --package-path "$here/metal-integration" --scratch-path "$build" --show-bin-path)/metal-present-check
log="$build/hosted.log"
if ! nice -n 10 "$checker" >"$build/hosted.out" 2>"$log"; then
  cat "$log" >&2
  echo "hosted Metal presentation check failed" >&2
  exit 1
fi
# Both operations must report their pixel-exact pass on the guest surface and
# the compositor output, in hosted mode rather than against a booted guest.
grep -F 'Clear passed' "$log" >/dev/null
grep -F 'Blit passed' "$log" >/dev/null
grep -F 'Hosted, no booted guest' "$log" >/dev/null
# The bounded failure and adversarial-input cases are part of the hosted
# pass: stale completions, an out-of-order release, indeterminate or never-
# submitted commands, an expired deadline, execution-deadline enforcement
# at the pre-commit resample, a GPU failure event, a drain timeout,
# malformed wire input and resource-authority refusal. Completion evidence
# validates the exact TMC1 epoch, serial, surface and phase, not merely a
# matching phase byte.
grep -F 'Stale-completion recovery passed' "$log" >/dev/null
grep -F 'Out-of-order release recovery passed' "$log" >/dev/null
grep -F 'Indeterminate submission recovery passed' "$log" >/dev/null
grep -F 'Deadline refusal passed' "$log" >/dev/null
grep -F 'Execution-deadline enforcement passed' "$log" >/dev/null
grep -F 'GPU failure recovery passed' "$log" >/dev/null
grep -F 'Drain-timeout recovery passed' "$log" >/dev/null
grep -F 'Malformed-wire rejection passed' "$log" >/dev/null
grep -F 'Resource-authority rejection passed' "$log" >/dev/null
grep -F 'Unsubmitted-command atomicity passed' "$log" >/dev/null
if grep -F 'NOT VERIFIED' "$log" >/dev/null; then
  echo "hosted Metal presentation check reported NOT VERIFIED" >&2
  exit 1
fi
cat "$log"
echo "hosted Metal presentation check: clear and blit pixel-exact on surface and compositor output"
