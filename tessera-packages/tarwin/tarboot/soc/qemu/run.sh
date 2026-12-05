#!/bin/sh
# Boot tarboot's raw payload on QEMU `virt`, with this harness standing in
# for the SoC boot chain and the factory (see soc_chain.py): the aarch64
# payload at EL2, or with TARBOOT_ARCH=rv64 the rv64 payload in HS-mode after
# QEMU's SBI firmware.
#
#   run.sh <BOOT.TIR> <BOOT.SIG> <trusted UTC seconds> <work directory> [<seconds>]
#
# The set given is slot A's. TARBOOT_SET_B and TARBOOT_SIG_B name slot B's
# archive and signature, TARBOOT_SET_RECOVERY and TARBOOT_SIG_RECOVERY the
# recovery set's; a slot without a set has none on the machine. The enrolled
# root is the one that anchors slot A's signature: the Tessera release root
# of the device, or with TARBOOT_ROOT=platform the root its owner enrolled.
#
# Each run manufactures a new TPM with slot A active, unless TARBOOT_TPM=keep
# continues with the TPM the last run left in <work directory> (its slot
# variable and anti-rollback counter; `soc_chain.py state` and `update` read
# and change them between runs through tpm_offline in common.sh).
#
# TARBOOT_INTEGRITY=in-force (rv64) has a chain stage switch landing pads and
# shadow stacks on for supervisor mode before tarboot is entered
# (integrity-stage.S); otherwise tarboot finds them off and grantable.
# TARBOOT_DEVELOPER_MODE=1 has the chain declare developer mode.
# TARBOOT_RECOVERY_KEY=1 has it declare the recovery key combination held.
# The chain keeps 1 MiB across a warm reset as the panic record region;
# TARBOOT_PANIC_RECORD=none has it keep none, and TARBOOT_PANIC_RESET=1 asks
# the boot-path test kernel to commit a record there and reset the machine.
#
# The machine runs, across any restarts tarboot asks for, until the kernel
# powers it off, tarboot stops, or <seconds> pass. Prints the serial console.
# With TARBOOT_INSPECT set, the machine instead runs for TARBOOT_SETTLE
# seconds (default 5) after tarboot hands over to the kernel, then
# `$TARBOOT_INSPECT <QEMU monitor socket>` examines it before it is stopped,
# and run.sh exits with that command's status.
# Needs qemu-system-aarch64 (8.2 or later) or qemu-system-riscv64 (10.1 or
# later, for the RVA23 extensions; QEMU names another binary; TARBOOT_SBI
# names the SBI firmware image, which has to offer landing pads and shadow
# stacks through the firmware-features extension, as OpenSBI does from 1.7:
# with firmware that does not, tarboot refuses the machine), swtpm
# and python3 on PATH, and the Embedded Swift toolchain build.sh uses.
# TARBOOT_PREBUILT=1 uses the payload already built in <work directory>/build
# instead of building it.
set -eu
archive=${1:?usage: run.sh <BOOT.TIR> <BOOT.SIG> <trusted UTC seconds> <work directory> [<seconds>]}
signature=${2:?}
utc=${3:?}
work=${4:?}
seconds=${5:-120}
here=$(cd "$(dirname "$0")" && pwd)
arch=${TARBOOT_ARCH:-aarch64}
case $arch in
  aarch64)
    qemu=${QEMU:-qemu-system-aarch64} ram=0x40000000
    board="-machine virt,virtualization=on,gic-version=3,iommu=smmuv3 -cpu max" ;;
  rv64)
    # svade is the profile's A/D-bit behavior; QEMU's `max` otherwise picks
    # Svadu, which a tree then names instead.
    qemu=${QEMU:-qemu-system-riscv64} ram=0x80000000
    board="-machine virt,aia=aplic-imsic,iommu-sys=on -cpu max,svadu=off,svade=on
      ${TARBOOT_SBI:+-bios $TARBOOT_SBI}" ;;
  *) echo "run.sh: no raw payload for $arch" >&2; exit 2 ;;
esac
case ${TARBOOT_ROOT:-release} in
  release | platform) enrolled=${TARBOOT_ROOT:-release} ;;
  *) echo "run.sh: TARBOOT_ROOT is release or platform" >&2; exit 2 ;;
esac
chain="python3 $here/soc_chain.py"
. "$here/../../swiftq.sh"
. "$here/tpm.sh"
[ "${TARBOOT_PREBUILT:-}" = 1 ] || sh "$here/../build.sh" "$arch" "$work/build"

# Factory: a TPM with Tarwin's two NV indices, slot A active.
if [ "${TARBOOT_TPM:-}" != keep ]; then
  rm -rf "$work/tpm" && mkdir -p "$work/tpm"
  tpm_offline "$work" provision a
fi
# swtpm serves one QEMU process and exits with it.
serve_tpm() {
  rm -f "$work/tpm.ctrl"
  swtpm socket --tpm2 --tpmstate dir="$work/tpm" --ctrl type=unixio,path="$work/tpm.ctrl" \
    --daemon --pid file="$work/tpm.pid"
  while [ ! -S "$work/tpm.ctrl" ]; do sleep 0.1; done
}
trap 'kill "$(cat "$work/tpm.pid" 2>/dev/null)" 2>/dev/null || true' EXIT

# Chain: the boot sets, their signatures, the enrolled release root and the
# revocation list in memory, all described in /chosen.
$chain root "$signature" "$work/root.der"
$chain revocations 26 11 1 "$work/revocations"
size() { wc -c < "$1" | tr -d ' '; }
# Everything is loaded at fixed offsets from the start of RAM.
at() { printf '0x%x' $((ram + $1)); }
root_base=$(at 0x22100000) revocations_base=$(at 0x22101000)
panic_record=panic-record=u64:$(at 0x2c000000),0x100000
[ "${TARBOOT_PANIC_RECORD:-}" != none ] || panic_record=
# The display the chain left configured (BO-082): 640 by 480 pixels, blue in
# the low byte, in reserved memory. `unreserved` declares it in memory the
# tree leaves usable, which must not be described to the kernel.
framebuffer=framebuffer=${TARBOOT_FRAMEBUFFER:-reserved}:$(at 0x2d000000),640,480,2560/a8r8g8b8
[ "${TARBOOT_FRAMEBUFFER:-}" != none ] || framebuffer=
sets= loads=
place() { # property, archive, signature, archive address, signature address
  sets="$sets tarwin,$1=u64:$4,$(size "$2"),$5,$(size "$3")"
  loads="$loads -device loader,file=$2,addr=$4,force-raw=on
    -device loader,file=$3,addr=$5,force-raw=on"
}
place boot-set-a "$archive" "$signature" "$(at 0x20000000)" "$(at 0x22000000)"
[ -z "${TARBOOT_SET_B:-}" ] ||
  place boot-set-b "$TARBOOT_SET_B" "${TARBOOT_SIG_B:?}" "$(at 0x24000000)" "$(at 0x26000000)"
[ -z "${TARBOOT_SET_RECOVERY:-}" ] ||
  place boot-set-recovery "$TARBOOT_SET_RECOVERY" "${TARBOOT_SIG_RECOVERY:?}" \
    "$(at 0x28000000)" "$(at 0x2a000000)"
machine="$board -smp 2 -m 8G -display none
  -chardev socket,id=tpm,path=$work/tpm.ctrl -tpmdev emulator,id=tpm0,chardev=tpm
  -device tpm-tis-device,tpmdev=tpm0"
serve_tpm
# shellcheck disable=SC2086
"$qemu" $machine -machine dumpdtb="$work/virt.dtb" >/dev/null 2>&1
# shellcheck disable=SC2086
$chain tree "$work/virt.dtb" "$work/soc.dtb" "$arch" \
  tarwin,verified-boot=flag tarwin,iommu-covers-all=flag \
  ${TARBOOT_DEVELOPER_MODE:+tarwin,developer-mode=flag} \
  ${TARBOOT_RECOVERY_KEY:+tarwin,recovery-key=flag} \
  ${TARBOOT_PANIC_RESET:+tarboot-test,panic-reset=flag} \
  $panic_record \
  $framebuffer \
  tarwin,devicetree-specification=cells:0,4 \
  tarwin,boot-storage=cells:1,1,4,64,0 \
  tarwin,utc=u64:"$utc" \
  tarwin,$enrolled-root=u64:$root_base,"$(size "$work/root.der")" \
  tarwin,revocations=u64:$revocations_base,"$(size "$work/revocations")" \
  $sets
serve_tpm
rm -f "$work/console" && : > "$work/console"
# shellcheck disable=SC2086
[ -z "${TARBOOT_INSPECT:-}" ] || {
  rm -f "$work/monitor"
  machine="$machine -monitor unix:$work/monitor,server=on,wait=off"
}
# What firmware enters: tarboot, or the stage that enters tarboot.
entered="-kernel $work/build/tarboot.img"
case ${TARBOOT_INTEGRITY:-} in
  '') ;;
  in-force)
    [ "$arch" = rv64 ] || { echo "run.sh: TARBOOT_INTEGRITY is for rv64" >&2; exit 2; }
    tarboot_base=$(at 0x1000000)
    tarboot_swiftq clang -target riscv64-unknown-elf -march=rv64gc -mabi=lp64d -mno-relax \
      -DTARBOOT_BASE="$tarboot_base" -c "$here/integrity-stage.S" -o "$work/integrity-stage.o"
    tarboot_swiftq ld.lld --image-base 0 -Ttext 0 --oformat binary -o "$work/integrity-stage.img" "$work/integrity-stage.o"
    entered="-kernel $work/integrity-stage.img
      -device loader,file=$work/build/tarboot.img,addr=$tarboot_base,force-raw=on" ;;
  *) echo "run.sh: TARBOOT_INTEGRITY takes in-force" >&2; exit 2 ;;
esac
# shellcheck disable=SC2086
"$qemu" $machine -serial file:"$work/console" \
  $entered -dtb "$work/soc.dtb" $loads \
  -device loader,file="$work/root.der",addr=$root_base,force-raw=on \
  -device loader,file="$work/revocations",addr=$revocations_base,force-raw=on \
  >"$work/qemu.log" 2>&1 &
machine_pid=$!
# The kernel powers the machine off; a stopped tarboot leaves it idle.
waited=0 status=0
[ -z "${TARBOOT_INSPECT:-}" ] || status=1  # until the kernel is inspected
while kill -0 $machine_pid 2>/dev/null && [ $waited -lt "$seconds" ] &&
  ! grep -q '^tarboot: stopped' "$work/console"; do
  if [ -n "${TARBOOT_INSPECT:-}" ] && grep -q '^tarboot: kernel measured and installed' "$work/console"
  then
    sleep "${TARBOOT_SETTLE:-5}"
    status=0
    $TARBOOT_INSPECT "$work/monitor" >&2 || status=$?
    break
  fi
  sleep 1
  waited=$((waited + 1))
done
kill $machine_pid 2>/dev/null || true
wait $machine_pid 2>/dev/null || true
# Let swtpm store its state before anything reads it offline.
while kill -0 "$(cat "$work/tpm.pid" 2>/dev/null)" 2>/dev/null; do sleep 0.1; done
cat "$work/console"
exit $status
