#!/bin/sh
# Prove tarboot's x64 transfer on QEMU q35 under EDK II (Main.swift):
#
#   run.sh <work directory> [<processors>] [<cpu model>]
#
# PROBE_FIVE_LEVEL=1 has the probe turn five-level paging on first, as
# firmware of a machine with 57-bit addressing leaves it (EDK II on QEMU
# runs four-level), so the switch has to leave it.
#
# Builds tarboot's x64 application (../../uefi/build.sh; the probe links its
# modules and its Entry.S unchanged), builds the probe, boots it, and
# requires:
#   - every processor reported its own evidence,
#   - the stand-in kernel was entered with rdi = the boot information block,
#     on tarboot's own four-level map (CR3 changed, CR4.LA57 clear) with
#     firmware's global translations evicted (CR4.PGE clear),
#   - QEMU itself shows every other processor in the state INIT leaves it
#     in: at the reset vector, protected mode off.
# Exit status 0 only then.
#
# EDK2_CODE and EDK2_VARS name the firmware code image and a variable store
# template for q35. Needs qemu-system-x86_64 (QEMU names another binary),
# mtools, openssl and python3 on PATH, and the toolchain build.sh uses.
# TARBOOT_X64_ACCEL names the accelerator; without it the machine runs on
# the host processor through KVM where the host offers it, as the rest of
# the tree's x64 machines do: under TCG the firmware of QEMU 6.2 does not
# answer the section 5.1 survey of every processor.
set -eu
usage='usage: run.sh <work directory> [<processors>] [<cpu model>]'
work=${1:?$usage}
processors=${2:-4}
cpu=${3:-max}
code=${EDK2_CODE:?set EDK2_CODE to the EDK II code image for x64 q35}
vars=${EDK2_VARS:?set EDK2_VARS to an EDK II variable store template}
here=$(cd "$(dirname "$0")" && pwd)
tarboot=$(cd "$here/../.." && pwd)
. "$tarboot/swiftq.sh"
qemu=${QEMU:-qemu-system-x86_64}
accel=${TARBOOT_X64_ACCEL:-}
if [ -z "$accel" ]; then
  accel=tcg
  if [ -w /dev/kvm ]; then accel=kvm; fi
fi
swiftc=${EMBEDDED_SWIFTC:-$(command -v swiftc)}
mkdir -p "$work"
out=$work/build

# The application build wants trust material; the probe never reads it.
if [ "${TARBOOT_PREBUILT:-}" != 1 ]; then
  python3 "$tarboot/soc/qemu/soc_chain.py" revocations 26 11 1 "$work/revocations"
  openssl req -x509 -newkey ed25519 -nodes -subj /CN=probe -keyout "$work/root.key" \
    -outform DER -out "$work/root.der" 2>/dev/null
  TARBOOT_RELEASE_ROOT=$work/root.der TARBOOT_REVOCATIONS=$work/revocations \
    sh "$tarboot/uefi/build.sh" x64 "$out"
fi
pe=x86_64-unknown-windows-msvc
five=
depth=4
if [ "${PROBE_FIVE_LEVEL:-}" = 1 ]; then five="-D PROBE_FIVE_LEVEL" depth=5; fi
# shellcheck disable=SC2086
tarboot_swiftq nice -n 10 "$swiftc" -target x86_64-unknown-none-elf -enable-experimental-feature Embedded \
  -enable-experimental-feature RawLayout -enable-experimental-feature Extern \
  -enable-builtin-module -wmo -O -Xfrontend -disable-stack-protector -parse-as-library \
  -I "$out" -D TARBOOT_EFI_PE_COFF $five -no-allocations -module-name TransferProbe -emit-ir \
  -o "$out/probe.ll" "$tarboot/uefi/Support.swift" "$tarboot/uefi/x64/Machine.swift" \
  "$here/Main.swift"
tarboot_swiftq nice -n 10 clang -target $pe -mno-stack-arg-probe -flto -O2 -Wno-override-module \
  -c "$out/probe.ll" -o "$out/probe.obj"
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
mcopy -i "$work/esp.img" "$image" ::/EFI/BOOT/BOOTX64.EFI

cp "$vars" "$work/vars.fd"
rm -f "$work/console" "$work/monitor" && : > "$work/console"
"$qemu" -accel "$accel" -machine q35,smm=on -global driver=cfi.pflash01,property=secure,value=on \
  -cpu "$cpu" -smp "$processors" -m "${GUEST_MEMORY:-6G}" \
  -display none -monitor unix:"$work/monitor",server,nowait -serial file:"$work/console" \
  -drive if=pflash,format=raw,readonly=on,file="$code" \
  -drive if=pflash,format=raw,file="$work/vars.fd" \
  -drive if=none,id=boot,format=raw,file="$work/esp.img" \
  -device nvme,drive=boot,serial=tarwin0 >"$work/qemu.log" 2>&1 &
machine_pid=$!
trap 'kill $machine_pid 2>/dev/null || true' EXIT
waited=0
while kill -0 $machine_pid 2>/dev/null && [ $waited -lt "${SECONDS_LIMIT:-90}" ] &&
  ! grep -q '^X64-PROBE \(DONE\|FAIL\)' "$work/console"; do
  sleep 1
  waited=$((waited + 1))
done
grep '^X64-PROBE' "$work/console" || true
python3 "$here/check.py" "$work/console" "$work/monitor" "$processors" $depth
