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
