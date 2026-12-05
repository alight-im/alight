#!/bin/sh
# Start tarboot's PE32+ UEFI application on QEMU under EDK II (`virt` for
# aarch64, `q35` when TARBOOT_ARCH=x64, the RISC-V `virt` in HS-mode when
# TARBOOT_ARCH=rv64), from the removable-media path of an
# NVMe disk, with a TPM 2.0 holding Tarwin's two NV indices (decision
# BO-054).
#
#   run.sh <release root DER> <work directory> [<ESP file>...] [-- <seconds>]
#
# Each ESP file is copied to \EFI\TARWIN\ under its own name, or under
# <name> when given as <name>=<file> (a boot set `BOOT-A.TIR` and its
# `BOOT-A.SIG`, for instance); `BOOT-RECOVERY.*` go to the same folder of a
# second disk, the recovery volume. Prints the serial console.
#
# Each run manufactures a new TPM with slot A active, unless TARBOOT_TPM=keep
# continues with the TPM the last run left in <work directory>.
#
# When the variable store enforces Secure Boot, SECURE_BOOT_KEY and
# SECURE_BOOT_CERT name a PEM key and certificate enrolled in its `db`; the
# image is then signed with `sbsign`. Unsigned, such firmware refuses to
# load tarboot at all.
#
# TARBOOT_PLATFORM_STANDIN=1 puts the platform stand-in (platform/, decision
# BO-066) on the removable-media path and tarboot at \EFI\TARWIN\TARBOOT.EFI:
# firmware starts the stand-in, which reports UEFI 2.10 and ACPI 6.5 and has
# firmware load tarboot. Without it, firmware starts tarboot, which refuses
# EDK II on QEMU for its UEFI 2.70 and old ACPI (TARWIN-B0004). On x64 the
# stand-in is for a host-processor machine: QEMU's emulated x64 processors
# still lack section 5.1 features and are refused first (decision BO-069).
# The rv64 stand-in uses the same flat PE32+ form as tarboot's rv64
# application (decision BO-071). The rv64 machine ordinarily has no IOMMU:
# QEMU's platform RISC-V IOMMU comes out of reset with DMA off and the EDK II
# build QEMU ships does not program one, so behind it firmware cannot read the
# disk tarboot is on. With firmware that does program one, TARBOOT_RV64_IOMMU=1
# adds it; QEMU 11 or later is required for a RIMT covering every requester ID.
# TARBOOT_PREBUILT=1 uses the tarboot.efi already in <work directory>/build.
# TARBOOT_ROOT=platform builds tarboot with the root given enrolled as the
# root the machine's owner enrolled instead of the Tessera release root.
# TARBOOT_PANIC_RESET=1 asks the boot-path test kernel, through a file in
# QEMU's firmware configuration, to commit a panic record and reset the
# machine.
# TARBOOT_INSPECT names a command that examines the running machine through
# its QEMU monitor (`$TARBOOT_INSPECT <monitor socket>`, exit status 0 when
# it found what it looks for). The application has no console once it has
# left boot services, so from the admission line on the command is run every
# few seconds; when it first succeeds the machine runs TARBOOT_SETTLE
# seconds more (default 5), the command examines it once more with its
# output shown, and run.sh exits with that status, or with 1 when the
# command never succeeded.
#
# The machine runs, across any restarts tarboot asks for, until the kernel
# powers it off, tarboot hands back to firmware (`tarboot: stopped`) or
# <seconds> pass.
#
# EDK2_CODE and EDK2_VARS name the firmware code image and a variable store
# template (pflash images as distributions ship them for the machine; the
# aarch64 ones are padded to 64 MiB). Needs qemu-system-aarch64,
# qemu-system-x86_64 or qemu-system-riscv64 (QEMU names another binary), swtpm, mtools and python3
# on PATH, and the toolchain build.sh uses. GUEST_CPU, GUEST_CPUS and
# GUEST_MEMORY change the machine's CPU model, CPU count and memory.
set -eu
usage='usage: run.sh <release root DER> <work directory> [<ESP file>...] [-- <seconds>]'
root=${1:?$usage}
work=${2:?$usage}
shift 2
code=${EDK2_CODE:?set EDK2_CODE to the EDK II code image for the machine}
vars=${EDK2_VARS:?set EDK2_VARS to an EDK II variable store template}
here=$(cd "$(dirname "$0")" && pwd)
arch=${TARBOOT_ARCH:-aarch64}
# The spare root port of `virt` reserves every bus number left, so the IORT
# QEMU builds maps all of the root complex's requester IDs to the SMMU.
# Without it the IDs of absent buses go to the ITS directly, which tarboot
# counts as devices outside the IOMMU (decisions BO-056, BO-066).
# The aarch64 machine has a display firmware drives (`ramfb`, a graphics
# output protocol over memory firmware reserves), so the framebuffer
# description of section 6.6 is exercised (decision BO-082).
# Firmware takes that memory from RAM as reserved, so the map describes less
# than the 16 GiB of section 5.2 that the machine's SMBIOS memory devices
# state (decision BO-083).
case $arch in
  aarch64)
    qemu=${QEMU:-qemu-system-aarch64} removable=BOOTAA64.EFI
    machine="-machine virt,virtualization=on,gic-version=3,iommu=smmuv3
      -device tpm-tis-device,tpmdev=tpm0 -device pcie-root-port,id=spare,bus-reserve=254
      -device ramfb" ;;
  x64)
    qemu=${QEMU:-qemu-system-x86_64} removable=BOOTX64.EFI
    # On the host processor where the host offers it: only a real processor
    # can meet section 5.1 on x64, and QEMU 6.2's TCG does not even answer
    # the admission survey of every processor. TARBOOT_X64_ACCEL overrides.
    accel=${TARBOOT_X64_ACCEL:-}
    if [ -z "$accel" ]; then
      accel=tcg
      if [ -w /dev/kvm ]; then accel=kvm; fi
    fi
    machine="-accel $accel -machine q35,smm=on -global driver=cfi.pflash01,property=secure,value=on
      -device intel-iommu,intremap=on -device tpm-tis,tpmdev=tpm0" ;;
  rv64)
    qemu=${QEMU:-qemu-system-riscv64} removable=BOOTRISCV64.EFI
    # QEMU's platform RISC-V IOMMU is the only virtual rv64 IOMMU whose
    # RIMT can cover every requester ID. It comes out of reset with DMA off,
    # so it is enabled only on explicit request: the firmware named by
    # EDK2_CODE must have a RISC-V IOMMU driver, or it cannot read the disk
    # even to load tarboot. QEMU 11 writes the complete 0..0xffff mapping;
    # older RIMTs leave the top requester ID uncovered and tarboot rightly
    # refuses them (decision BO-071).
    iommu=
    if [ "${TARBOOT_RV64_IOMMU:-}" = 1 ]; then
      qemu_version=$("$qemu" --version | sed -n 's/^QEMU emulator version \([0-9][0-9]*\).*$/\1/p')
      [ -n "$qemu_version" ] && [ "$qemu_version" -ge 11 ] || {
        echo "run.sh: TARBOOT_RV64_IOMMU=1 needs QEMU 11 or later" >&2
        exit 2
      }
      iommu=",iommu-sys=on"
    fi
    machine="-machine virt,aia=aplic-imsic,acpi=on$iommu -device tpm-tis-device,tpmdev=tpm0
      ${TARBOOT_SBI:+-bios $TARBOOT_SBI}" ;;
  *) echo "run.sh: no UEFI application for $arch" >&2; exit 2 ;;
esac
chain="python3 $here/../../soc/qemu/soc_chain.py"
soc=$here/../../soc/qemu
seconds=60
mkdir -p "$work"
tpm_offline() { (here=$soc && . "$soc/tpm.sh" && tpm_offline "$@"); }
$chain revocations 26 11 1 "$work/revocations"
case ${TARBOOT_ROOT:-release} in
  release) enrolled=TARBOOT_RELEASE_ROOT ;;
  platform) enrolled=TARBOOT_PLATFORM_ROOT ;;
  *) echo "run.sh: TARBOOT_ROOT is release or platform" >&2; exit 2 ;;
esac
[ "${TARBOOT_PREBUILT:-}" = 1 ] ||
  env "$enrolled=$root" TARBOOT_REVOCATIONS="$work/revocations" \
    sh "$here/../build.sh" "$arch" "$work/build"

# The EFI system partition, as a whole-disk FAT volume in a sparse file of
# the size section 5.2 requires of boot storage (BOOT_DISK_SIZE overrides).
rm -f "$work/esp.img"
truncate -s "${BOOT_DISK_SIZE:-256G}" "$work/esp.img"
mformat -i "$work/esp.img" -F ::
mmd -i "$work/esp.img" ::/EFI ::/EFI/BOOT ::/EFI/TARWIN
install() { # image, name, path on the volume: signed when a key is given
  image=$1
  if [ -n "${SECURE_BOOT_KEY:-}" ] && [ "${TARBOOT_UNSIGNED:-}" != "$2" ]; then
    sbsign --key "$SECURE_BOOT_KEY" --cert "${SECURE_BOOT_CERT:?set SECURE_BOOT_CERT}" \
      --output "$work/$2.signed.efi" "$image" >/dev/null
    image=$work/$2.signed.efi
  fi
  mcopy -i "$work/esp.img" "$image" "$3"
}
if [ "${TARBOOT_PLATFORM_STANDIN:-}" = 1 ] && [ "$arch" != aarch64 ] && [ "$arch" != x64 ] && [ "$arch" != rv64 ]; then
  echo "run.sh: the platform stand-in exists for aarch64, x64 and rv64 only" >&2
  exit 2
fi
if [ "${TARBOOT_PLATFORM_STANDIN:-}" = 1 ]; then
  sh "$here/platform/build.sh" "$arch" "$work/platform"
  install "$work/platform/platform.efi" platform "::/EFI/BOOT/$removable"
  install "$work/build/tarboot.efi" tarboot ::/EFI/TARWIN/TARBOOT.EFI
else
  install "$work/build/tarboot.efi" tarboot "::/EFI/BOOT/$removable"
fi
recovery=
rm -f "$work/recovery.img"
while [ $# -gt 0 ]; do
  if [ "$1" = -- ]; then seconds=${2:?$usage}; break; fi
  case $1 in
    *=*) file=${1#*=} name=${1%%=*} ;;
    *) file=$1 name=$(basename "$1") ;;
  esac
  case $name in
    BOOT-RECOVERY.*)
      # tarboot reads the recovery set from a volume other than the one it
      # was started from: a second disk.
      if [ -z "$recovery" ]; then
        truncate -s 1G "$work/recovery.img"
        mformat -i "$work/recovery.img" -F ::
        mmd -i "$work/recovery.img" ::/EFI ::/EFI/TARWIN
        recovery="-drive if=none,id=recovery,format=raw,file=$work/recovery.img
          -device nvme,drive=recovery,serial=tarwin1"
      fi
      mcopy -i "$work/recovery.img" "$file" "::/EFI/TARWIN/$name" ;;
    *) mcopy -i "$work/esp.img" "$file" "::/EFI/TARWIN/$name" ;;
  esac
  shift
done

# Factory: a TPM with Tarwin's two NV indices, slot A active.
if [ "${TARBOOT_TPM:-}" != keep ]; then
  rm -rf "$work/tpm" && mkdir -p "$work/tpm"
  tpm_offline "$work" provision a uefi
fi
rm -f "$work/tpm.ctrl"
swtpm socket --tpm2 --tpmstate dir="$work/tpm" --ctrl type=unixio,path="$work/tpm.ctrl" \
  --daemon --pid file="$work/tpm.pid"
while [ ! -S "$work/tpm.ctrl" ]; do sleep 0.1; done
trap 'kill "$(cat "$work/tpm.pid" 2>/dev/null)" 2>/dev/null || true' EXIT

# Firmware's variables start from the template, unless TARBOOT_VARS=keep
# continues with those the previous run left.
if [ "${TARBOOT_VARS:-}" != keep ] || [ ! -f "$work/vars.fd" ]; then cp "$vars" "$work/vars.fd"; fi
rm -f "$work/console" && : > "$work/console"
monitor=none
[ -z "${TARBOOT_INSPECT:-}" ] || {
  rm -f "$work/monitor"
  monitor=unix:$work/monitor,server=on,wait=off
}
# shellcheck disable=SC2086
"$qemu" $machine -cpu "${GUEST_CPU:-max}" -smp "${GUEST_CPUS:-2}" -m "${GUEST_MEMORY:-16G}" \
  -display none -monitor "$monitor" -serial file:"$work/console" \
  -drive if=pflash,format=raw,readonly=on,file="$code" \
  -drive if=pflash,format=raw,file="$work/vars.fd" \
  -chardev socket,id=tpm,path="$work/tpm.ctrl" -tpmdev emulator,id=tpm0,chardev=tpm \
  -drive if=none,id=boot,format=raw,file="$work/esp.img" \
  -device nvme,drive=boot,serial=tarwin0 -device virtio-rng-pci $recovery \
  ${TARBOOT_PANIC_RESET:+-fw_cfg name=opt/tarboot-test/panic-reset,string=1} \
  >"$work/qemu.log" 2>&1 &
machine_pid=$!
# The kernel powers the machine off; a tarboot that hands back to firmware
# says so, and firmware then idles or tries other boot options.
waited=0 status=0
[ -z "${TARBOOT_INSPECT:-}" ] || status=1  # until the kernel is inspected
while kill -0 $machine_pid 2>/dev/null && [ $waited -lt "$seconds" ] &&
  ! grep -q '^tarboot: stopped' "$work/console"; do
  if [ -n "${TARBOOT_INSPECT:-}" ] && [ $((waited % 3)) = 0 ] &&
    grep -q '^tarboot: kernel measured and installed' "$work/console" &&
    $TARBOOT_INSPECT "$work/monitor" >/dev/null 2>&1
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
cat "$work/console"
exit $status
