#!/bin/sh
# Boot a complete section 6.3 boot set through tarboot's raw payload (TARBOOT_ARCH: aarch64, rv64)
# on QEMU `virt`, to the kernel's first instruction and beyond:
#
#   boot.sh <work directory> [<seconds>]
#
# 1. builds the payload and the boot-path test kernel (kernel/),
# 2. links every image with tarwin-image-link and signs it (note 2) under a
#    fresh disposable QEMU-only identity (tarwin-loader's sign-fixture makes
#    the identity; tarwin-image-sign prepares the message, openssl signs it),
# 3. packs the boot set with tarboot-set and signs the archive,
# 4. runs the payload twice (run.sh) and requires the kernel's own verdict,
#    `BOOT-TEST PASS`, both times, at two different placements (section 7.6).
#
# 5. runs a set flagged `debug` on a chain in developer mode and requires the
#    security state to say so and the kernel to find developer mode measured.
#
# Exit status 0 only then. Needs what run.sh needs, plus an OpenSSL with
# ML-DSA (3.5 or later) as `openssl` on PATH or named by OPENSSL.
set -eu
work=${1:?usage: boot.sh <work directory> [<seconds>]}
seconds=${2:-180}
here=$(cd "$(dirname "$0")" && pwd)
. "$here/common.sh"
prepare
pack_set BOOT A 1

utc=$(date +%s)
bases=
for round in 1 2; do
  TARBOOT_PREBUILT=1 "$here/run.sh" "$set/BOOT.TIR" "$set/BOOT.SIG" "$utc" "$work" "$seconds" \
    > "$work/console.$round"
  cat "$work/console.$round"
  grep -q '^BOOT-TEST PASS' "$work/console.$round" || {
    echo "boot.sh: round $round did not reach the kernel's PASS" >&2; exit 1; }
  bases="$bases $(grep -E 'kernel-(physical|virtual)=' "$work/console.$round" | tr -d ' \r\n')"
done
# shellcheck disable=SC2086
set -- $bases
[ "$1" != "$2" ] || { echo "boot.sh: both boots placed the kernel identically" >&2; exit 1; }
echo "boot.sh: two boots to kernel entry at different placements"

# Section 6.6: the security state. Both boots above were of a release set
# under verified boot and nothing else; a set whose signed configuration
# carries the `debug` flag, on a chain in developer mode, reports both, and
# the kernel finds developer mode measured (decision BO-077).
state() { sed -n 's/^ *security=0*\([0-9a-fA-F]\)[[:space:]]*$/\1/p' "$1" | tr -d '\r'; }
[ "$(state "$work/console.1")" = 1 ] || {
  echo "boot.sh: a release set under verified boot reported another security state" >&2; exit 1; }
pack_set DEBUG A 1 "" '"debug"'
TARBOOT_PREBUILT=1 TARBOOT_DEVELOPER_MODE=1 "$here/run.sh" "$set/DEBUG.TIR" "$set/DEBUG.SIG" \
  "$utc" "$work" "$seconds" > "$work/console.debug"
cat "$work/console.debug"
grep -q '^BOOT-TEST PASS' "$work/console.debug" || {
  echo "boot.sh: the debug set in developer mode did not reach the kernel's PASS" >&2; exit 1; }
[ "$(state "$work/console.debug")" = 7 ] || {
  echo "boot.sh: the debug set in developer mode reported another security state" >&2; exit 1; }
echo "boot.sh: debug image and developer mode reported and measured"
