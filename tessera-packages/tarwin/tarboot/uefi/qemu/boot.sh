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
# 4. sets developer mode in the protected slot object and requires the next
#    boot to report and measure it and to leave it set (decision BO-077).
#    That boot continues with the firmware variables of the one before, and
#    has to be handed the same panic record region (decision BO-081).
# 5. has the kernel commit a panic record and reset the machine, and requires
#    the boot firmware starts after the reset to be told of that record and
#    to find it intact (decision BO-081).
# 6. builds tarboot with the set's root enrolled as the root the machine's
#    owner enrolled, and requires that boot to report a standard
#    installation (decision BO-077).
#
# Exit status 0 only then. Needs what run.sh needs with Secure Boot: EDK2_CODE,
# an EDK2_VARS that enforces Secure Boot, and SECURE_BOOT_KEY and
# SECURE_BOOT_CERT for a key enrolled in its `db` (tarboot refuses a machine
# whose Secure Boot is off) — secure-boot-vars.sh makes the three of them out
# of any formatted EDK II variable store of the machine's architecture; plus
# an OpenSSL with ML-DSA (3.5 or later) as `openssl` on PATH or named by OPENSSL.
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
  TARBOOT_PLATFORM_STANDIN=1 TARBOOT_PREBUILT=$prebuilt sh "$uefi/run.sh" "$work/root.der" \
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

# Section 6.6: the security state. Both boots above were under Secure Boot
# and nothing else. With developer mode set in the protected slot object, as
# the running system sets it, the next boot reports it, the kernel finds it
# measured, and the object still holds it afterwards (decision BO-077).
state() { sed -n 's/^ *security=0*\([0-9a-fA-F]\)[[:space:]]*$/\1/p' "$1" | tr -d '\r'; }
[ "$(state "$work/console.1")" = 1 ] || {
  echo "boot.sh: a release set under Secure Boot reported another security state" >&2; exit 1; }
. "$here/tpm.sh"
tpm_offline "$work/uefi" update developer=1
TARBOOT_TPM=keep TARBOOT_VARS=keep TARBOOT_PLATFORM_STANDIN=1 TARBOOT_PREBUILT=1 sh "$uefi/run.sh" "$work/root.der" \
  "$work/uefi" "$set/BOOT-A.TIR" "$set/BOOT-A.SIG" -- "$seconds" > "$work/console.developer"
cat "$work/console.developer"
grep -q '^BOOT-TEST PASS' "$work/console.developer" || {
  echo "boot.sh: the boot in developer mode did not reach the kernel's PASS" >&2; exit 1; }
[ "$(state "$work/console.developer")" = 5 ] || {
  echo "boot.sh: the boot in developer mode reported another security state" >&2; exit 1; }
tpm_offline "$work/uefi" state | grep -q ' developer=1$' || {
  echo "boot.sh: booting dropped developer mode from the protected slot object" >&2; exit 1; }
echo "boot.sh: developer mode reported, measured and kept"

# Sections 6.6 and 28.4, decision BO-081: the panic record region. Every
# boot is handed one; the boot that continued with the variables of the one
# before is handed the same pages, and none of them holds a record.
word() { sed -n "s/^ *$1=\\([0-9a-fA-F]*\\)[[:space:]]*\$/\\1/p" "$2" | tr -d '\r'; }
kept=$(word panic-region "$work/console.2")
case $kept in '' | *[!0]*) ;; *) kept= ;; esac
[ -n "$kept" ] || { echo "boot.sh: the kernel was handed no panic record region" >&2; exit 1; }
[ "$(word panic-region "$work/console.developer")" = "$kept" ] || {
  echo "boot.sh: the next boot was handed another panic record region" >&2; exit 1; }
case $(word panic-record "$work/console.developer") in
  *[!0]*) echo "boot.sh: a previous panic record was stated where none was written" >&2; exit 1 ;;
esac
echo "boot.sh: the panic record region is the same pages across boots"

# A kernel that commits a record in the region and resets warm is followed,
# through firmware and tarboot again, by a boot that is told where the record
# is and finds every byte of it: firmware kept the pages' contents and
# tarboot claimed them before anything else was allocated. The TPM is a new
# one, so the slot has the tries for two boots.
TARBOOT_VARS=keep TARBOOT_PANIC_RESET=1 TARBOOT_PLATFORM_STANDIN=1 TARBOOT_PREBUILT=1 sh "$uefi/run.sh" \
  "$work/root.der" "$work/uefi" "$set/BOOT-A.TIR" "$set/BOOT-A.SIG" -- "$((seconds * 2))" \
  > "$work/console.panic"
cat "$work/console.panic"
grep -q '^boot-test kernel: panic record committed, resetting' "$work/console.panic" &&
  grep -q '^boot-test kernel: previous panic record collected' "$work/console.panic" &&
  [ "$(grep -c '^BOOT-TEST PASS' "$work/console.panic")" = 1 ] &&
  ! grep -q '^BOOT-TEST FAIL' "$work/console.panic" || {
  echo "boot.sh: the boot after a panic was not handed the panic record" >&2; exit 1; }
[ "$(word panic-region "$work/console.panic" | sort -u)" = "$kept" ] &&
  [ "$(word panic-record "$work/console.panic" | tail -n 1)" = "$kept" ] || {
  echo "boot.sh: the panic record was not stated in the region both boots were handed" >&2
  exit 1; }
echo "boot.sh: panic record handed to the boot after a reset"

# Section 6.6, decision BO-082: where firmware drives a display (aarch64
# here), the kernel is told of its framebuffer; the test kernel has checked
# that tarboot's splash is still in it at kernel entry, that the mode is one
# it can draw to and that the map keeps it from usable memory.
if [ "${TARBOOT_ARCH:-aarch64}" = aarch64 ]; then
  case $(word framebuffer "$work/console.1") in
    *[!0]*) ;;
    *) echo "boot.sh: the kernel was not told of firmware's framebuffer" >&2; exit 1 ;;
  esac
  grep -q "ok   the framebuffer holds tarboot's splash at kernel entry" "$work/console.1" &&
    grep -q "ok   the framebuffer's last pixel holds what is drawn to it" "$work/console.1" || {
    echo "boot.sh: the kernel did not find tarboot's splash or could not draw to firmware's framebuffer" >&2
    exit 1; }
  echo "boot.sh: firmware's framebuffer and tarboot's splash described to the kernel"
fi

# Section 6.6, the standard-installation bit (decision BO-077): the same set
# on a machine whose tarboot holds the set's root as the root its owner
# enrolled, and no release root. This rebuilds tarboot, so it comes last.
TARBOOT_ROOT=platform TARBOOT_PLATFORM_STANDIN=1 sh "$uefi/run.sh" "$work/root.der" \
  "$work/uefi" "$set/BOOT-A.TIR" "$set/BOOT-A.SIG" -- "$seconds" > "$work/console.platform"
cat "$work/console.platform"
grep -q '^BOOT-TEST PASS' "$work/console.platform" || {
  echo "boot.sh: the set under the owner's root did not reach the kernel's PASS" >&2; exit 1; }
[ "$(state "$work/console.platform")" = 9 ] || {
  echo "boot.sh: the set under the owner's root reported another security state" >&2; exit 1; }
echo "boot.sh: a set under the owner's root reported as a standard installation"
