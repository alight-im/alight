#!/bin/sh
# Prove tarboot's rv64 hart survey and transfer on QEMU `virt` under EDK II
# (Main.swift):
#
#   run.sh <work directory> [<harts>] [<cpu model>]
#
# Builds tarboot's rv64 application (../../uefi/build.sh; the probe links
# its modules and its Entry.S unchanged), builds the probe, boots it, and
# requires:
#   - every hart of firmware's MADT reported evidence, the others each
#     started through SBI HSM for their own vlenb and their own record of
#     supervisor control-flow integrity and stopped again,
#   - every hart reported landing pads and shadow stacks as its SBI firmware
#     will grant them (PROBE_INTEGRITY=grantable, the default, which needs
#     firmware with those firmware-features, OpenSBI 1.7 or later, named by
#     TARBOOT_SBI) or as unavailable (PROBE_INTEGRITY=unavailable, for
#     firmware without them, which tarboot refuses),
#   - the stand-in kernel was entered in HS-mode with a0 = the boot hart,
#     a1 = the boot information block, satp = 0 and interrupts off, every
#     other hart stopped as SBI HSM reports it.
# Exit status 0 only then.
#
# EDK2_CODE and EDK2_VARS name the firmware code image and a variable store
# template for the RISC-V `virt` machine. Needs qemu-system-riscv64 (QEMU
# names another binary), mtools, openssl and python3 on PATH, and the
# toolchain build.sh uses. PROBE_MACHINE adds machine properties
# (`iommu-sys=on`, for instance; the boot disk is virtio then, because that
# firmware's NVMe driver cannot read behind an IOMMU it does not program).
set -eu
usage='usage: run.sh <work directory> [<harts>] [<cpu model>]'
work=${1:?$usage}
harts=${2:-4}
cpu=${3:-max}
code=${EDK2_CODE:?set EDK2_CODE to the EDK II code image for RISC-V virt}
vars=${EDK2_VARS:?set EDK2_VARS to an EDK II variable store template}
here=$(cd "$(dirname "$0")" && pwd)
tarboot=$(cd "$here/../.." && pwd)
. "$tarboot/swiftq.sh"
qemu=${QEMU:-qemu-system-riscv64}
swiftc=${EMBEDDED_SWIFTC:-$(command -v swiftc)}
mkdir -p "$work"
out=$work/build

# The application build wants trust material; the probe never reads it.
if [ "${TARBOOT_PREBUILT:-}" != 1 ]; then
  python3 "$tarboot/soc/qemu/soc_chain.py" revocations 26 11 1 "$work/revocations"
  openssl req -x509 -newkey ed25519 -nodes -subj /CN=probe -keyout "$work/root.key" \
    -outform DER -out "$work/root.der" 2>/dev/null
  TARBOOT_RELEASE_ROOT=$work/root.der TARBOOT_REVOCATIONS=$work/revocations \
    sh "$tarboot/uefi/build.sh" rv64 "$out"
fi
tarboot_swiftq nice -n 10 "$swiftc" -Xcc -mstrict-align -Xcc -march=rv64gc_zicfilp1p0 -Xcc -menable-experimental-extensions -Xcc -fcf-protection=branch -Xcc -mabi=lp64d \
  -Xcc -mcmodel=medany -Xcc -mno-relax -Xllvm -max-jump-table-size=0 \
  -target riscv64-none-none-eabi \
  -enable-experimental-feature Embedded -enable-experimental-feature RawLayout \
  -enable-experimental-feature Extern -enable-builtin-module -wmo -O \
  -Xfrontend -disable-stack-protector -parse-as-library -I "$out" -no-allocations \
  -module-name TransferProbe -c -o "$out/probe.o" "$tarboot/uefi/Support.swift" \
  "$tarboot/uefi/rv64/Machine.swift" "$here/Main.swift"
tarboot_swiftq clang -target riscv64-unknown-elf -march=rv64gc -mabi=lp64d -mno-relax \
  -c "$here/Stub.S" -o "$out/stub.o"
tarboot_swiftq ld.lld -pie -z norelro -z max-page-size=4096 --no-dynamic-linker --gc-sections \
  -T "$tarboot/uefi/rv64/application.ld" -o "$out/probe.elf" \
  "$out/entry.o" "$out/probe.o" "$out/runtime.o" "$out/stub.o"
llvm-objcopy -O binary "$out/probe.elf" "$out/probe.efi"
sh "$tarboot/soc/rv64/landing-pads.sh" "$out/probe.elf" "$out/probe.efi"

rm -f "$work/esp.img"
truncate -s 64M "$work/esp.img"
mformat -i "$work/esp.img" -F ::
mmd -i "$work/esp.img" ::/EFI ::/EFI/BOOT
mcopy -i "$work/esp.img" "$out/probe.efi" ::/EFI/BOOT/BOOTRISCV64.EFI

case ${PROBE_MACHINE:-} in
  *iommu*) disk="-device virtio-blk-pci,drive=boot" ;;
  *) disk="-device nvme,drive=boot,serial=tarwin0" ;;
esac
cp "$vars" "$work/vars.fd"
rm -f "$work/console" && : > "$work/console"
# shellcheck disable=SC2086
"$qemu" -machine "virt,aia=aplic-imsic,acpi=on${PROBE_MACHINE:+,$PROBE_MACHINE}" \
  -cpu "$cpu" -smp "$harts" -m "${GUEST_MEMORY:-4G}" ${TARBOOT_SBI:+-bios "$TARBOOT_SBI"} \
  -display none -monitor none -serial file:"$work/console" \
  -drive if=pflash,format=raw,readonly=on,file="$code" \
  -drive if=pflash,format=raw,file="$work/vars.fd" \
  -drive if=none,id=boot,format=raw,file="$work/esp.img" $disk >"$work/qemu.log" 2>&1 &
machine_pid=$!
trap 'kill $machine_pid 2>/dev/null || true' EXIT
waited=0
while kill -0 $machine_pid 2>/dev/null && [ $waited -lt "${SECONDS_LIMIT:-120}" ] &&
  ! grep -q '^RV64-PROBE \(DONE\|FAIL\)' "$work/console"; do
  sleep 1
  waited=$((waited + 1))
done
sleep 1
grep '^RV64-PROBE' "$work/console" || true
python3 "$here/check.py" "$work/console" "$harts" "${PROBE_INTEGRITY:-grantable}"
