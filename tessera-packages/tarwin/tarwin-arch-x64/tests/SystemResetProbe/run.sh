#!/bin/sh
# Execute the real x64 ACPI system-reset boundary on QEMU. The measured path
# is the production validated register model and x64ACPIResetSystemIO terminal
# port write. Because an accepted reset never returns, the pass marker printed
# immediately before the call plus QEMU's clean `-no-reboot` exit is the
# positive evidence. X64_QEMU names another qemu-system-x86_64.
set -eu

here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
root=$(CDPATH= cd -- "$here/../.." && pwd)
kcore=$(CDPATH= cd -- "$root/../kcore" && pwd)
qemu=${X64_QEMU:-qemu-system-x86_64}

if ! command -v "$qemu" >/dev/null 2>&1; then
  echo "x64 system reset: NOT RUN, no $qemu"
  exit 0
fi

out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT HUP INT TERM

clang --target=x86_64-unknown-elf -ffreestanding -c "$here/Boot.S" -o "$out/Boot.o"
clang --target=x86_64-unknown-elf -ffreestanding -c \
  "$root/Sources/TarwinArchX64Asm/Entry.S" -o "$out/Entry.o"
clang --target=x86_64-unknown-elf -ffreestanding -c \
  "$root/Sources/TarwinArchX64Asm/Memory.S" -o "$out/Memory.o"

object() { # module, extra swiftc arguments..., sources
  module=$1; shift
  nice -n 10 swiftc -wmo -parse-as-library -target x86_64-unknown-none-elf \
    -enable-experimental-feature Embedded -enable-experimental-feature Extern \
    -enable-experimental-feature RawLayout -enable-builtin-module \
    -Osize -no-allocations -Xcc -mno-sse -Xcc -mno-sse2 -Xcc -mno-mmx -Xcc -mno-red-zone \
    -Xcc -fcf-protection=full \
    -Xllvm -min-jump-table-entries=2147483647 -Xllvm -trap-unreachable \
    -Xfrontend -disable-stack-protector -Xfrontend -function-sections \
    -module-name "$module" "$@" -c -o "$out/$module.o"
}
object KCore -emit-module -emit-module-path "$out/KCore.swiftmodule" \
  "$kcore"/Sources/KCore/*.swift
object TarwinArchX64 -I "$out" -emit-module \
  -emit-module-path "$out/TarwinArchX64.swiftmodule" \
  "$root"/Sources/TarwinArchX64/*.swift
object SystemResetProbe -I "$out" "$here/Probe.swift"

ld.lld --gc-sections -T "$here/probe.ld" \
  "$out/Boot.o" "$out/SystemResetProbe.o" "$out/TarwinArchX64.o" "$out/KCore.o" \
  "$out/Entry.o" "$out/Memory.o" \
  --defsym=tarwin_kernel_bootstrap=probe_fail \
  --defsym=tarwin_kernel_thread_exit=probe_fail \
  --defsym=tarwin_x64_exception_dispatch=probe_fail \
  --defsym=tarwin_x64_thread_work=probe_fail \
  -o "$out/system-reset-probe.elf"

set +e
timeout 10s "$qemu" \
  -accel tcg -cpu max -smp 1 -m 128 -display none -nodefaults -monitor none -no-reboot \
  -machine q35 \
  -device isa-debug-exit,iobase=0xf4,iosize=0x04 \
  -serial "file:$out/uart" \
  -kernel "$out/system-reset-probe.elf" \
  >"$out/qemu.log" 2>&1
status=$?
set -e
cat "$out/qemu.log"
cat "$out/uart" 2>/dev/null || :

# isa-debug-exit returns ((value << 1) | 1): 0x12 is 37 on the bounded
# absence path. A checksum-valid q35 FADT reset register is the normal case;
# absence means this emulator image cannot provide execution evidence.
if [ "$status" -eq 37 ] && grep -F 'X64-SYSTEM-RESET-ABSENT' "$out/uart" >/dev/null 2>&1; then
  echo "x64 system reset: NOT RUN, firmware reset-register evidence absent"
  exit 0
fi
if [ "$status" -ne 0 ]; then
  echo "qemu system-reset probe exited with status $status" >&2
  exit 1
fi
grep -Fx 'X64-SYSTEM-RESET' "$out/uart" >/dev/null
if grep -Fq 'X64-SYSTEM-RESET-FAIL' "$out/uart"; then
  echo "x64 system-reset probe reported failure" >&2
  exit 1
fi

echo "x64 system reset: exact validated FADT system-I/O terminal write passed"
