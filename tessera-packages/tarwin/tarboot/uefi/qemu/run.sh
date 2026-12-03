#!/bin/sh
# Start tarboot's PE32+ UEFI application on QEMU `virt` under EDK II, from
# the removable-media path of an NVMe disk, with a TPM 2.0 holding Tarwin's
# two NV indices (decision BO-054).
#
#   run.sh <release root DER> <work directory> [<ESP file>...] [-- <seconds>]
#
# Each ESP file is copied to \EFI\TARWIN\ (a boot set `BOOT-A.TIR` and its
# `BOOT-A.SIG`, for instance). Prints the serial console.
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
# EDK II on QEMU `virt` for its UEFI 2.70 and ACPI 6.3 (TARWIN-B0004).
# TARBOOT_PREBUILT=1 uses the tarboot.efi already in <work directory>/build.
#
# The machine runs until the kernel powers it off or <seconds> pass.
#
# EDK2_CODE and EDK2_VARS name the firmware code image and a variable store
# template (64 MiB pflash images, as distributions ship for `virt`). Needs
# qemu-system-aarch64 (QEMU names another binary), swtpm, mtools and python3
# on PATH, and the toolchain build.sh uses.
set -eu
usage='usage: run.sh <release root DER> <work directory> [<ESP file>...] [-- <seconds>]'
root=${1:?$usage}
work=${2:?$usage}
shift 2
code=${EDK2_CODE:?set EDK2_CODE to the EDK II code image for aarch64 virt}
vars=${EDK2_VARS:?set EDK2_VARS to an EDK II variable store template}
here=$(cd "$(dirname "$0")" && pwd)
qemu=${QEMU:-qemu-system-aarch64}
chain="python3 $here/../../soc/qemu/soc_chain.py"
seconds=60
mkdir -p "$work"
$chain revocations 26 11 1 "$work/revocations"
[ "${TARBOOT_PREBUILT:-}" = 1 ] ||
  TARBOOT_RELEASE_ROOT=$root TARBOOT_REVOCATIONS=$work/revocations \
    "$here/../build.sh" aarch64 "$work/build"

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
if [ "${TARBOOT_PLATFORM_STANDIN:-}" = 1 ]; then
  "$here/platform/build.sh" aarch64 "$work/platform"
  install "$work/platform/platform.efi" platform ::/EFI/BOOT/BOOTAA64.EFI
  install "$work/build/tarboot.efi" tarboot ::/EFI/TARWIN/TARBOOT.EFI
else
  install "$work/build/tarboot.efi" tarboot ::/EFI/BOOT/BOOTAA64.EFI
fi
while [ $# -gt 0 ]; do
  if [ "$1" = -- ]; then seconds=${2:?$usage}; break; fi
  mcopy -i "$work/esp.img" "$1" "::/EFI/TARWIN/$(basename "$1")"
  shift
done

# Factory: a TPM with Tarwin's two NV indices, slot A active.
rm -rf "$work/tpm" && mkdir -p "$work/tpm"
swtpm socket --tpm2 --tpmstate dir="$work/tpm" --server type=unixio,path="$work/tpm.data" \
  --flags not-need-init --daemon --pid file="$work/tpm.pid"
while [ ! -S "$work/tpm.data" ]; do sleep 0.1; done
$chain provision "$work/tpm.data" a
kill "$(cat "$work/tpm.pid")" 2>/dev/null || true
while kill -0 "$(cat "$work/tpm.pid" 2>/dev/null)" 2>/dev/null; do sleep 0.1; done
rm -f "$work/tpm.ctrl"
swtpm socket --tpm2 --tpmstate dir="$work/tpm" --ctrl type=unixio,path="$work/tpm.ctrl" \
  --daemon --pid file="$work/tpm.pid"
while [ ! -S "$work/tpm.ctrl" ]; do sleep 0.1; done
trap 'kill "$(cat "$work/tpm.pid" 2>/dev/null)" 2>/dev/null || true' EXIT

# The spare root port reserves every bus number left, so the IORT QEMU builds
# maps all of the root complex's requester IDs to the SMMU. Without it the
# IDs of absent buses go to the ITS directly, which tarboot counts as devices
# outside the IOMMU (decisions BO-056, BO-066).
cp "$vars" "$work/vars.fd"
rm -f "$work/console"
timeout "$seconds" "$qemu" \
  -machine virt,virtualization=on,gic-version=3,iommu=smmuv3 -cpu max -smp 2 -m "${GUEST_MEMORY:-16G}" \
  -display none -monitor none -serial file:"$work/console" \
  -drive if=pflash,format=raw,readonly=on,file="$code" \
  -drive if=pflash,format=raw,file="$work/vars.fd" \
  -chardev socket,id=tpm,path="$work/tpm.ctrl" -tpmdev emulator,id=tpm0,chardev=tpm \
  -device tpm-tis-device,tpmdev=tpm0 \
  -drive if=none,id=boot,format=raw,file="$work/esp.img" \
  -device nvme,drive=boot,serial=tarwin0 -device virtio-rng-pci \
  -device pcie-root-port,id=spare,bus-reserve=254 || true
cat "$work/console"
