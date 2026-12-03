#!/bin/sh
# Boot a complete section 6.3 boot set through tarboot's PE32+ UEFI
# application on QEMU `virt` under EDK II with Secure Boot enforcing, to the
# kernel's first instruction and beyond (decision BO-066):
#
#   boot.sh <work directory> [<seconds>]
#
# 1. builds the boot-path test kernel and a signed boot set for slot A, as
#    the raw payload's boot.sh does (../../soc/qemu/common.sh),
# 2. builds tarboot.efi with that set's root enrolled and puts it, behind the
#    platform stand-in (platform/), on the EFI system partition with the set,
# 3. runs the machine twice (run.sh) and requires the kernel's own verdict,
#    `BOOT-TEST PASS`, both times, at two different placements (section 7.6).
#
# Exit status 0 only then. Needs what run.sh needs with Secure Boot: EDK2_CODE,
# an EDK2_VARS that enforces Secure Boot, and SECURE_BOOT_KEY and
# SECURE_BOOT_CERT for a key enrolled in its `db` (tarboot refuses a machine
# whose Secure Boot is off); plus an OpenSSL with ML-DSA (3.5 or later) as
# `openssl` on PATH or named by OPENSSL.
set -eu
work=${1:?usage: boot.sh <work directory> [<seconds>]}
seconds=${2:-180}
uefi=$(cd "$(dirname "$0")" && pwd)
here=$(cd "$uefi/../../soc/qemu" && pwd)
: "${SECURE_BOOT_KEY:?set SECURE_BOOT_KEY and SECURE_BOOT_CERT: tarboot needs Secure Boot on}"
. "$here/common.sh"
prepare
pack_set BOOT-A A 1
"$openssl" x509 -in "$identity/root.pem" -outform DER -out "$work/root.der"

bases=
prebuilt=
for round in 1 2; do
  TARBOOT_PLATFORM_STANDIN=1 TARBOOT_PREBUILT=$prebuilt "$uefi/run.sh" "$work/root.der" \
    "$work/uefi" "$set/BOOT-A.TIR" "$set/BOOT-A.SIG" -- "$seconds" > "$work/console.$round"
  prebuilt=1
  cat "$work/console.$round"
  grep -q '^BOOT-TEST PASS' "$work/console.$round" || {
    echo "boot.sh: round $round did not reach the kernel's PASS" >&2; exit 1; }
  bases="$bases $(grep -E 'kernel-(physical|virtual)=' "$work/console.$round" | tr -d ' \r\n')"
done
# shellcheck disable=SC2086
set -- $bases
[ "$1" != "$2" ] || { echo "boot.sh: both boots placed the kernel identically" >&2; exit 1; }
echo "boot.sh: two boots to kernel entry at different placements"
