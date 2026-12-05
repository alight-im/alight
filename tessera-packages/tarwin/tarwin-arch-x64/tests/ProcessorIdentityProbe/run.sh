#!/bin/sh
# Execute the exact x64 CPUID object on the local machine. CPUID is an
# unprivileged architectural instruction, so a syscall-only Linux user probe
# observes the same leaf registers without replacing the implementation.
set -eu

here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
. "$here/../compile-queue.sh"
root=$(CDPATH= cd -- "$here/../.." && pwd)
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT HUP INT TERM

x64_swiftq_compile clang --target=x86_64-unknown-elf -ffreestanding -c \
  "$here/Probe.S" -o "$out/Probe.o"
x64_swiftq_compile clang --target=x86_64-unknown-elf -ffreestanding -c \
  "$root/Sources/TarwinArchX64Asm/Entry.S" -o "$out/Entry.o"
x64_swiftq_compile ld.lld "$out/Probe.o" "$out/Entry.o" -o "$out/processor-identity-probe"

set +e
"$out/processor-identity-probe" >"$out/probe.log" 2>&1
status=$?
set -e
cat "$out/probe.log"
if [ "$status" -ne 0 ]; then
  echo "x64 processor-identity probe exited with status $status" >&2
  exit 1
fi
grep -Fx 'X64-CPUID-IDENTITY-EXACT' "$out/probe.log" >/dev/null

echo "x64 processor identity: exact CPUID execution passed"
