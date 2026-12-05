#!/bin/sh
# Prove tarboot's aarch64 transfer on QEMU `virt` under EDK II (Main.swift):
#
#   run.sh <work directory> [<processors>] [<cpu model>]
#
# Builds tarboot's aarch64 application (../../uefi/build.sh; the probe links
# its modules and its Entry.S unchanged), builds the probe, boots it, and
# requires:
#   - every CPU reported the identification registers it read itself, the
#     others each started through PSCI for that read and powered off again,
#   - with TARBOOT_ADMISSION=admitted (the default), every CPU met the
#     mandatory section 5.1 feature admission,
#   - the stand-in kernel was entered at EL2 with x0 = the boot information
#     block, EL2 translation off and IRQ and FIQ masked, every other CPU off
#     as PSCI reports it.
# Exit status 0 only then. TARBOOT_ADMISSION=any keeps the transfer proof on
# a CPU model below section 5.1, where the production application must have
# refused before this point.
#
# EDK2_CODE and EDK2_VARS name the firmware code image and a variable store
# template for the aarch64 `virt` machine. Needs qemu-system-aarch64 (QEMU
# names another binary), mtools, openssl and python3 on PATH, and the
# toolchain build.sh uses.
set -eu
usage='usage: run.sh <work directory> [<processors>] [<cpu model>]'
work=${1:?$usage}
processors=${2:-4}
cpu=${3:-max}
code=${EDK2_CODE:?set EDK2_CODE to the EDK II code image for aarch64 virt}
vars=${EDK2_VARS:?set EDK2_VARS to an EDK II variable store template}
here=$(cd "$(dirname "$0")" && pwd)
tarboot=$(cd "$here/../.." && pwd)
. "$tarboot/swiftq.sh"
qemu=${QEMU:-qemu-system-aarch64}
swiftc=${EMBEDDED_SWIFTC:-$(command -v swiftc)}
mkdir -p "$work"
out=$work/build
case ${TARBOOT_ADMISSION:-admitted} in
  admitted | any) ;;
  *) echo "run.sh: TARBOOT_ADMISSION must be admitted or any" >&2; exit 2 ;;
esac

# The application build wants trust material; the probe never reads it.
if [ "${TARBOOT_PREBUILT:-}" != 1 ]; then
  python3 "$tarboot/soc/qemu/soc_chain.py" revocations 26 11 1 "$work/revocations"
  openssl req -x509 -newkey ed25519 -nodes -subj /CN=probe -keyout "$work/root.key" \
    -outform DER -out "$work/root.der" 2>/dev/null
  TARBOOT_RELEASE_ROOT=$work/root.der TARBOOT_REVOCATIONS=$work/revocations \
    sh "$tarboot/uefi/build.sh" aarch64 "$out"
fi
pe=aarch64-unknown-windows-msvc
admission_flags=
if [ "${TARBOOT_ADMISSION:-admitted}" = admitted ]; then
  admission_flags='-D PROBE_REQUIRE_ADMISSION'
fi
# The optional define is two compiler arguments when present and empty when absent.
# shellcheck disable=SC2086
tarboot_swiftq nice -n 10 "$swiftc" -Xcc -mstrict-align -target aarch64-none-none-elf \
  -enable-experimental-feature Embedded -enable-experimental-feature RawLayout \
  -enable-experimental-feature Extern -enable-builtin-module -wmo -O \
  -Xfrontend -disable-stack-protector -parse-as-library -I "$out" \
  $admission_flags -no-allocations -module-name TransferProbe -emit-ir -o "$out/probe.ll" \
  "$tarboot/uefi/Support.swift" "$tarboot/uefi/aarch64/Machine.swift" "$here/Main.swift"
tarboot_swiftq nice -n 10 clang -target $pe -mstrict-align -mno-stack-arg-probe -flto -O2 \
  -Wno-override-module -c "$out/probe.ll" -o "$out/probe.obj"
tarboot_swiftq clang -target $pe -c "$here/Stub.S" -o "$out/stub.obj"
tarboot_swiftq lld-link /subsystem:efi_application /entry:efi_main /nodefaultlib /opt:ref \
  "/out:$out/probe.efi" "$out/probe.obj" "$out/runtime.obj" "$out/entry.obj" "$out/stub.obj"

image=$out/probe.efi
if [ -n "${SECURE_BOOT_KEY:-}" ]; then
  sbsign --key "$SECURE_BOOT_KEY" --cert "${SECURE_BOOT_CERT:?set SECURE_BOOT_CERT}" \
    --output "$out/probe.signed.efi" "$image" >/dev/null
  image=$out/probe.signed.efi
fi
rm -f "$work/esp.img"
truncate -s 64M "$work/esp.img"
mformat -i "$work/esp.img" -F ::
mmd -i "$work/esp.img" ::/EFI ::/EFI/BOOT
mcopy -i "$work/esp.img" "$image" ::/EFI/BOOT/BOOTAA64.EFI

cp "$vars" "$work/vars.fd"
rm -f "$work/console" && : > "$work/console"
"$qemu" -machine virt,virtualization=on,gic-version=3,acpi=on \
  -cpu "$cpu" -smp "$processors" -m "${GUEST_MEMORY:-4G}" \
  -display none -monitor none -serial file:"$work/console" \
  -drive if=pflash,format=raw,readonly=on,file="$code" \
  -drive if=pflash,format=raw,file="$work/vars.fd" \
  -drive if=none,id=boot,format=raw,file="$work/esp.img" \
  -device virtio-blk-pci,drive=boot >"$work/qemu.log" 2>&1 &
machine_pid=$!
trap 'kill $machine_pid 2>/dev/null || true' EXIT
waited=0
while kill -0 $machine_pid 2>/dev/null && [ $waited -lt "${SECONDS_LIMIT:-90}" ] &&
  ! grep -q '^AARCH64-PROBE \(DONE\|FAIL\)' "$work/console"; do
  sleep 1
  waited=$((waited + 1))
done
grep '^AARCH64-PROBE' "$work/console" || true
python3 "$here/check.py" "$work/console" "$processors" "${TARBOOT_ADMISSION:-admitted}"
