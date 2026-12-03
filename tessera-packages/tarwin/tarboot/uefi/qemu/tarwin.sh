#!/bin/sh
# Boot the composed Tarwin kernel through tarboot's PE32+ UEFI application on
# QEMU under EDK II with Secure Boot enforcing: milestone W0's boot path from
# firmware starting tarboot to the kernel running at its randomized virtual
# base.
#
#   tarwin.sh <work directory> <directory holding tarwin-kernel-<arch>.elf> [<seconds>]
#
# TARBOOT_ARCH names the architecture, aarch64 (the default), x64 or rv64.
# The kernel link is the one `tessera/build/tarwin-kernel/build-kernel.sh
# <arch> <directory>` writes. As in ../../soc/qemu/tarwin.sh it is converted
# and signed as the kernel image of a section 6.3 boot set, whose other
# members are the stand-ins of boot.sh; the application, behind the platform
# stand-in (platform/), verifies, measures, places and enters it exactly as
# on a machine. Before ExitBootServices the application reports the measured
# and installed kernel on the firmware console; after it neither the
# application nor the kernel has a console, so the kernel publishes the stage
# it reached in its boot record, which ../../soc/qemu/kernel_stage.py reads
# from the running machine. Passes when two boots both report the prepared
# kernel and reach `established` or a later stage at two different image
# bases (section 7.6).
#
# On x64 only a host processor can be admitted (decision BO-069): run.sh uses
# KVM where the host offers it. The rv64 firmware QEMU ships is refused at
# Secure Boot (decision BO-071); use firmware that enforces it.
#
# Needs what boot.sh needs, llvm-nm, and a QEMU whose CPU has what the kernel
# requires (10.1 or later).
set -eu
usage="usage: tarwin.sh <work directory> <directory holding tarwin-kernel-<arch>.elf> [<seconds>]"
work=${1:?$usage}
link_directory=${2:?$usage}
seconds=${3:-300}
arch=${TARBOOT_ARCH:-aarch64}
case $arch in
  aarch64) page=4000 ;;
  x64|rv64) page=1000 ;;
  *) echo "tarwin.sh: no UEFI kernel boot for $arch" >&2; exit 2 ;;
esac
uefi=$(cd "$(dirname "$0")" && pwd)
here=$(cd "$uefi/../../soc/qemu" && pwd)
: "${SECURE_BOOT_KEY:?set SECURE_BOOT_KEY and SECURE_BOOT_CERT: tarboot needs Secure Boot on}"
elf=$(cd "$link_directory" && pwd)/tarwin-kernel-$arch.elf
[ -f "$elf" ] || { echo "tarwin.sh: no $elf" >&2; exit 2; }
. "$here/common.sh"
prepare
image kernel "$elf" "$set/tarwin"
pack_set TARWIN A 1 "$set/tarwin"
"$openssl" x509 -in "$identity/root.pem" -outform DER -out "$work/root.der"

nm=${NM:-llvm-nm}
record=$("$nm" "$elf" | sed -n 's/^\([0-9a-f]*\) . __tarwin_boot_record$/\1/p')
[ -n "$record" ] || { echo "tarwin.sh: the link has no boot record symbol" >&2; exit 1; }
span=$(printf '%x' "$(sed -n 's/.*, \([0-9]*\) image bytes.*/\1/p' "$set/tarwin.layout")")

bases=
prebuilt=
for round in 1 2; do
  TARBOOT_PLATFORM_STANDIN=1 TARBOOT_PREBUILT=$prebuilt \
    TARBOOT_INSPECT="python3 $here/kernel_stage.py $record $span $page" \
    sh "$uefi/run.sh" "$work/root.der" "$work/uefi" \
    BOOT-A.TIR="$set/TARWIN.TIR" BOOT-A.SIG="$set/TARWIN.SIG" -- "$seconds" \
    > "$work/console.$round" 2> "$work/stage.$round" || true
  prebuilt=1
  cat "$work/console.$round" "$work/stage.$round"
  grep -q "tarboot: kernel measured and installed" "$work/console.$round" || {
    echo "tarwin.sh: round $round: tarboot did not report the measured kernel before exit" >&2
    exit 1
  }
  reached=$(sed -n 's/^stage \([0-9]*\)$/\1/p' "$work/stage.$round")
  # 3 is `established` in the kernel's boot record; later stages count on.
  [ "${reached:-0}" -ge 3 ] || {
    echo "tarwin.sh: round $round: the kernel did not reach the established stage" >&2; exit 1; }
  bases="$bases $(sed -n 's/^image base //p' "$work/stage.$round")"
done
# shellcheck disable=SC2086
set -- $bases
[ "$1" != "$2" ] || { echo "tarwin.sh: both boots ran the kernel at the same base" >&2; exit 1; }
echo "tarwin.sh: the Tarwin kernel established itself twice, at different bases"
