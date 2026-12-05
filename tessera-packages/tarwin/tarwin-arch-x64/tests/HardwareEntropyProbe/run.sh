#!/bin/sh
# Execute the exact x64 entropy primitive object on the local machine. RDSEED
# and RDRAND are user-visible architectural instructions, so this probe tests
# the production assembly boundary directly rather than modeling it in Swift.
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
x64_swiftq_compile ld.lld "$out/Probe.o" "$out/Entry.o" -o "$out/hardware-entropy-probe"

set +e
"$out/hardware-entropy-probe" >"$out/probe.log" 2>&1
status=$?
set -e
cat "$out/probe.log"
if [ "$status" -ne 0 ]; then
  echo "x64 hardware entropy probe exited with status $status" >&2
  exit 1
fi
grep -Fx 'x64 hardware entropy probe: PASS' "$out/probe.log" >/dev/null

echo "x64 hardware entropy: exact RDSEED/RDRAND primitive probe passed"
