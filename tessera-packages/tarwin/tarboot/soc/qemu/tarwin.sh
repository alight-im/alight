#!/bin/sh
# Boot the composed Tarwin kernel through tarboot's raw payload on QEMU
# `virt` (TARBOOT_ARCH: aarch64, the default, or rv64): milestone W0's boot
# path from the SoC chain's handover to the kernel running at its randomized
# virtual base.
#
#   tarwin.sh <work directory> <directory holding tarwin-kernel-<arch>.elf>
#
# The kernel link is the one `tessera/build/tarwin-kernel/build-kernel.sh
# <arch> <directory>` writes. It is converted and signed as the kernel
# image of a section 6.3 boot set (the other members are the stand-ins of
# boot.sh), and tarboot verifies, measures, places and enters it exactly as
# on a device. The kernel has no console yet; it publishes the stage it
# reached in its boot record, which kernel_stage.py reads from the running
# machine. Passes when two boots both reach `established` or a later stage
# (on its own tables at the drawn base, direct map mapped, transition window
# dropped, traps installed; what the kernel does after that is its own
# check, `tessera/build/tarwin-kernel/boot-check.sh`) at two different
# image bases.
#
# Needs what boot.sh needs, llvm-nm, and a QEMU whose `max` CPU has what the
# kernel requires (10.1 or later).
set -eu
usage="usage: tarwin.sh <work directory> <directory holding tarwin-kernel-<arch>.elf>"
work=${1:?$usage}
link_directory=${2:?$usage}
here=$(cd "$(dirname "$0")" && pwd)
elf=$(cd "$link_directory" && pwd)/tarwin-kernel-${TARBOOT_ARCH:-aarch64}.elf
[ -f "$elf" ] || { echo "tarwin.sh: no $elf" >&2; exit 2; }
. "$here/common.sh"
prepare
image kernel "$elf" "$set/tarwin"
pack_set TARWIN A 1 "$set/tarwin"

nm=${NM:-llvm-nm}
record=$("$nm" "$elf" | sed -n 's/^\([0-9a-f]*\) . __tarwin_boot_record$/\1/p')
[ -n "$record" ] || { echo "tarwin.sh: the link has no boot record symbol" >&2; exit 1; }
# The kernel's page: the granule its base is aligned to.
case $arch in aarch64) page=4000 ;; *) page=1000 ;; esac
span=$(printf '%x' "$(sed -n 's/.*, \([0-9]*\) image bytes.*/\1/p' "$set/tarwin.layout")")

utc=$(date +%s)
bases=
for round in 1 2; do
  TARBOOT_PREBUILT=1 TARBOOT_INSPECT="python3 $here/kernel_stage.py $record $span $page" \
    sh "$here/run.sh" "$set/TARWIN.TIR" "$set/TARWIN.SIG" "$utc" "$work" 300 \
    > "$work/console.$round" 2> "$work/stage.$round" || true
  cat "$work/console.$round" "$work/stage.$round"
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
