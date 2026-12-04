#!/bin/sh
# Execute the real x64 ACPI system-reset boundary on QEMU. The measured path
# is the production validated register model and x64ACPIResetSystemIO terminal
# port write. Because an accepted reset never returns, the pass marker printed
# immediately before the call plus QEMU's clean `-no-reboot` exit is the
# positive evidence. X64_QEMU names another qemu-system-x86_64,
# EMBEDDED_SWIFTC (or SWIFTC) the swift.org compiler whose freestanding
# Embedded library Xcode does not carry, and LLVM_OBJDUMP another
# llvm-objdump for the scalar-image scan.
set -eu

here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
root=$(CDPATH= cd -- "$here/../.." && pwd)
qemu=${X64_QEMU:-qemu-system-x86_64}
objdump=${LLVM_OBJDUMP:-}

if ! command -v "$qemu" >/dev/null 2>&1; then
  echo "x64 system reset: NOT RUN, no $qemu"
  exit 0
fi
# Embedded Swift's freestanding standard library is in the swift.org
# toolchains, not in Xcode's compiler. Resolve the compiler and its sibling
# LLVM tools explicitly; every compiler and linker invocation then enters the
# machine-wide queue even when this probe is run directly.
queue=${TARWIN_SWIFTQ:-}
if [ -z "$queue" ]; then queue=$(command -v swiftq 2>/dev/null || true); fi
if [ -z "$queue" ]; then
  echo "swiftq is required for x64 system-reset compiler invocations" >&2
  exit 2
fi
queued() { "$queue" run "$@"; }

compiler=${EMBEDDED_SWIFTC:-${SWIFTC:-swiftc}}
case $compiler in
  */*) ;;
  *) compiler=$(command -v "$compiler" 2>/dev/null || true) ;;
esac
if [ -z "$compiler" ] || [ ! -x "$compiler" ]; then
  echo "no Embedded Swift compiler; set EMBEDDED_SWIFTC" >&2
  exit 2
fi
compiler_bin=$(CDPATH= cd -- "$(dirname -- "$compiler")" && pwd)
if [ -n "${EMBEDDED_CLANG:-}" ]; then
  clang=$EMBEDDED_CLANG
elif [ -x "$compiler_bin/clang" ]; then
  clang=$compiler_bin/clang
else
  clang=clang
fi
if [ -n "${EMBEDDED_LLD:-}" ]; then
  lld=$EMBEDDED_LLD
elif [ -x "$compiler_bin/ld.lld" ]; then
  lld=$compiler_bin/ld.lld
else
  lld=ld.lld
fi
if [ -z "$objdump" ]; then
  if [ -x "$compiler_bin/llvm-objdump" ]; then
    objdump=$compiler_bin/llvm-objdump
  elif command -v llvm-objdump >/dev/null 2>&1; then
    objdump=llvm-objdump
  elif command -v xcrun >/dev/null 2>&1 && xcrun -f llvm-objdump >/dev/null 2>&1; then
    objdump=$(xcrun -f llvm-objdump)
  else
    echo "x64 system reset: NOT RUN, no llvm-objdump"
    exit 0
  fi
fi

out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT HUP INT TERM

cat >"$out/embedded-check.swift" <<'SWIFT'
@_cdecl("embedded_check")
func embeddedCheck() -> Int { 1 }
SWIFT
if ! queued "$compiler" -target x86_64-unknown-none-elf -parse-as-library \
  -enable-experimental-feature Embedded -enable-experimental-feature Extern \
  -wmo -Osize -no-allocations -c "$out/embedded-check.swift" \
  -o "$out/embedded-check.o" 2>"$out/embedded-check.log"; then
  cat "$out/embedded-check.log" >&2
  echo "$compiler cannot compile Embedded Swift for x86_64-unknown-none-elf;" >&2
  echo "set EMBEDDED_SWIFTC to a swift.org toolchain compiler" >&2
  exit 2
fi
rm -f "$out/embedded-check.swift" "$out/embedded-check.o" "$out/embedded-check.log"

queued "$clang" --target=x86_64-unknown-elf -ffreestanding -c "$here/Boot.S" -o "$out/Boot.o"
queued "$clang" --target=x86_64-unknown-elf -ffreestanding -c \
  "$root/Sources/TarwinArchX64Asm/Entry.S" -o "$out/Entry.o"
queued "$clang" --target=x86_64-unknown-elf -ffreestanding -c \
  "$root/Sources/TarwinArchX64Asm/Memory.S" -o "$out/Memory.o"

object() { # module, extra swiftc arguments..., sources
  module=$1; shift
  # First try the kernel's general-purpose-register target exactly. x64's
  # Embedded Swift runtime support is still emitted for the baseline SSE ABI
  # on some toolchains, so a backend failure there is retried with SSE merely
  # enabled for dead runtime support; the linked executable is scanned below
  # and may not retain any vector or x87 register use. The boot harness
  # enables SSE, as the other x64 probes do, for compiler-emitted
  # copies in probe code.
  if ! queued "$compiler" -wmo -parse-as-library -target x86_64-unknown-none-elf \
    -enable-experimental-feature Embedded -enable-experimental-feature Extern \
    -enable-experimental-feature RawLayout -enable-builtin-module \
    -Osize -no-allocations -Xcc -mno-sse -Xcc -mno-sse2 -Xcc -mno-mmx -Xcc -mno-red-zone \
    -Xcc -fcf-protection=full \
    -Xllvm -min-jump-table-entries=2147483647 -Xllvm -trap-unreachable \
    -Xfrontend -disable-stack-protector -Xfrontend -function-sections \
    -module-name "$module" "$@" -c -o "$out/$module.o" \
    >"$out/$module.exact.log" 2>&1; then
    queued "$compiler" -wmo -parse-as-library -target x86_64-unknown-none-elf \
      -enable-experimental-feature Embedded -enable-experimental-feature Extern \
      -enable-experimental-feature RawLayout -enable-builtin-module \
      -Osize -no-allocations -Xcc -mno-red-zone \
      -Xcc -fcf-protection=full \
      -Xllvm -min-jump-table-entries=2147483647 -Xllvm -trap-unreachable \
      -Xfrontend -disable-stack-protector -Xfrontend -function-sections \
      -module-name "$module" "$@" -c -o "$out/$module.o" \
      >"$out/$module.sse.log" 2>&1 || {
        cat "$out/$module.exact.log" >&2
        cat "$out/$module.sse.log" >&2
        return 1
      }
  fi
}
# Compile the measured production dependency closure, not unrelated kernel
# packages: the probe exercises the ACPI reset model, its system-I/O port
# primitive and the MMIO/canonical-address predicates the production file
# type-checks against. The module keeps its production name so Probe.swift
# imports exactly the API spelling the package exports.
object TarwinArchX64 -emit-module \
  -emit-module-path "$out/TarwinArchX64.swiftmodule" \
  "$root"/Sources/TarwinArchX64/ACPIReset.swift \
  "$root"/Sources/TarwinArchX64/CanonicalAddress.swift \
  "$root"/Sources/TarwinArchX64/MMIO.swift \
  "$root"/Sources/TarwinArchX64/PortIO.swift
object SystemResetProbe -I "$out" "$here/Probe.swift"

queued "$lld" --gc-sections -T "$here/probe.ld" \
  "$out/Boot.o" "$out/SystemResetProbe.o" "$out/TarwinArchX64.o" \
  "$out/Entry.o" "$out/Memory.o" \
  --defsym=tarwin_kernel_bootstrap=probe_fail \
  --defsym=tarwin_kernel_thread_exit=probe_fail \
  --defsym=tarwin_x64_exception_dispatch=probe_fail \
  --defsym=tarwin_x64_thread_work=probe_fail \
  -o "$out/system-reset-probe.elf"

# The measured machine is scalar integer and port/MMIO code. Garbage
# collection has already dropped unreferenced runtime support, so scanning
# the exact executable makes the SSE compile fallback incapable of weakening
# the evidence: any retained vector or x87 register use anywhere in the booted
# image fails the probe before the machine runs.
"$objdump" -d --no-show-raw-insn "$out/system-reset-probe.elf" \
  >"$out/system-reset-probe.disassembly"
if awk -F'\t' 'NF >= 2 { print $2 " " $3 }' "$out/system-reset-probe.disassembly" \
  | grep -E '%[xyz]mm|%mm[0-7]|%st' >&2; then
  echo "the x64 system-reset probe image uses a vector or x87 register" >&2
  exit 1
fi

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
