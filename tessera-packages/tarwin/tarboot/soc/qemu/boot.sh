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
# 6. on rv64, boots once more behind a chain stage that switches landing pads
#    and shadow stacks on for supervisor mode before tarboot runs, and
#    requires the kernel to be entered with both in force (decision BO-079).
#
# 7. has the kernel commit a panic record and reset the machine, and requires
#    the boot after it to be told of that record and to find it intact; and
#    boots on a chain that keeps no panic record region (decision BO-081).
#
# 8. boots on a chain that enrolled the set's root as the root the device's
#    owner enrolled, and requires the security state to report a standard
#    installation (decision BO-077).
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
  TARBOOT_PREBUILT=1 sh "$here/run.sh" "$set/BOOT.TIR" "$set/BOOT.SIG" "$utc" "$work" "$seconds" \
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
TARBOOT_PREBUILT=1 TARBOOT_DEVELOPER_MODE=1 sh "$here/run.sh" "$set/DEBUG.TIR" "$set/DEBUG.SIG" \
  "$utc" "$work" "$seconds" > "$work/console.debug"
cat "$work/console.debug"
grep -q '^BOOT-TEST PASS' "$work/console.debug" || {
  echo "boot.sh: the debug set in developer mode did not reach the kernel's PASS" >&2; exit 1; }
[ "$(state "$work/console.debug")" = 7 ] || {
  echo "boot.sh: the debug set in developer mode reported another security state" >&2; exit 1; }
echo "boot.sh: debug image and developer mode reported and measured"

# Section 5.1 on rv64: the boots above entered tarboot with landing pads and
# shadow stacks off and grantable. Behind a chain that has them in force,
# tarboot and the kernel it enters run under them (decision BO-079).
if [ "$arch" = rv64 ]; then
  integrity() { sed -n 's/^ *supervisor-integrity=0*\([0-9a-fA-F]\)[[:space:]]*$/\1/p' "$1" | tr -d '\r'; }
  [ "$(integrity "$work/console.1")" = 0 ] || {
    echo "boot.sh: a chain that switched nothing on entered the kernel with integrity in force" >&2
    exit 1; }
  TARBOOT_PREBUILT=1 TARBOOT_INTEGRITY=in-force sh "$here/run.sh" "$set/BOOT.TIR" "$set/BOOT.SIG" \
    "$utc" "$work" "$seconds" > "$work/console.integrity"
  cat "$work/console.integrity"
  grep -q '^BOOT-TEST PASS' "$work/console.integrity" || {
    echo "boot.sh: with landing pads in force the boot did not reach the kernel's PASS" >&2; exit 1; }
  [ "$(integrity "$work/console.integrity")" = 3 ] || {
    echo "boot.sh: the kernel was not entered with landing pads and shadow stacks in force" >&2
    exit 1; }
  echo "boot.sh: booted with landing pads and shadow stacks in force"
fi

# Sections 6.6 and 28.4: every boot above was told of the chain's panic
# record region and of no previous record. A kernel that commits a record
# there and resets is followed by a boot that is told where the record is; a
# chain without a region boots a kernel that is told of neither.
word() { sed -n "s/^ *$1=0*\\([0-9a-fA-F]*\\)[[:space:]]*\$/\\1/p" "$2" | tr -d '\r'; }
[ -n "$(word panic-region "$work/console.1")" ] && [ -z "$(word panic-record "$work/console.1")" ] || {
  echo "boot.sh: a first boot was not told of an empty panic record region" >&2; exit 1; }
TARBOOT_PREBUILT=1 TARBOOT_PANIC_RESET=1 sh "$here/run.sh" "$set/BOOT.TIR" "$set/BOOT.SIG" \
  "$utc" "$work" "$seconds" > "$work/console.panic"
cat "$work/console.panic"
grep -q '^boot-test kernel: panic record committed, resetting' "$work/console.panic" &&
  grep -q '^boot-test kernel: previous panic record collected' "$work/console.panic" &&
  [ "$(grep -c '^BOOT-TEST PASS' "$work/console.panic")" = 1 ] &&
  ! grep -q '^BOOT-TEST FAIL' "$work/console.panic" || {
  echo "boot.sh: the boot after a panic was not handed the panic record" >&2; exit 1; }
TARBOOT_PREBUILT=1 TARBOOT_PANIC_RECORD=none sh "$here/run.sh" "$set/BOOT.TIR" "$set/BOOT.SIG" \
  "$utc" "$work" "$seconds" > "$work/console.norecord"
cat "$work/console.norecord"
grep -q '^BOOT-TEST PASS' "$work/console.norecord" &&
  [ -z "$(word panic-region "$work/console.norecord")" ] || {
  echo "boot.sh: a chain without a panic record region did not boot without one" >&2; exit 1; }
echo "boot.sh: panic record handed to the boot after a reset"

# Section 6.6 (decision BO-082): the first boot was told of the display the
# chain left configured, with the geometry the chain declared, and found
# tarboot's splash still in it at kernel entry; the boot of a chain that
# declares one in memory it leaves usable is told of none.
[ -n "$(word framebuffer "$work/console.1")" ] &&
  [ "$(printf '%d' "0x$(word framebuffer-width "$work/console.1")")" = 640 ] &&
  [ "$(printf '%d' "0x$(word framebuffer-height "$work/console.1")")" = 480 ] &&
  [ "$(printf '%d' "0x$(word framebuffer-stride "$work/console.1")")" = 640 ] &&
  grep -q "ok   the framebuffer holds tarboot's splash at kernel entry" "$work/console.1" || {
  echo "boot.sh: the kernel was not told of the chain's framebuffer and splash" >&2; exit 1; }
TARBOOT_PREBUILT=1 TARBOOT_FRAMEBUFFER=unreserved sh "$here/run.sh" "$set/BOOT.TIR" "$set/BOOT.SIG" \
  "$utc" "$work" "$seconds" > "$work/console.noframebuffer"
cat "$work/console.noframebuffer"
grep -q '^BOOT-TEST PASS' "$work/console.noframebuffer" &&
  [ -z "$(word framebuffer "$work/console.noframebuffer")" ] || {
  echo "boot.sh: a framebuffer in usable memory was described to the kernel" >&2; exit 1; }
echo "boot.sh: the chain's framebuffer described to the kernel"

# Section 6.6, the standard-installation bit (decision BO-077): the same set
# on a chain that holds the set's root as the root the device's owner
# enrolled, and no release root.
TARBOOT_PREBUILT=1 TARBOOT_ROOT=platform sh "$here/run.sh" "$set/BOOT.TIR" "$set/BOOT.SIG" \
  "$utc" "$work" "$seconds" > "$work/console.platform"
cat "$work/console.platform"
grep -q '^BOOT-TEST PASS' "$work/console.platform" || {
  echo "boot.sh: the set under the owner's root did not reach the kernel's PASS" >&2; exit 1; }
[ "$(state "$work/console.platform")" = 9 ] || {
  echo "boot.sh: the set under the owner's root reported another security state" >&2; exit 1; }
echo "boot.sh: a set under the owner's root reported as a standard installation"
