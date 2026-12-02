#!/bin/sh
# Execute the exact x64 machine-context object on the local machine. The
# ordinary primitive's non-CET path uses only user-visible architectural
# operations, so this probe performs a real two-context ping-pong without
# replacing privileged assembly with a model.
set -eu

here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
root=$(CDPATH= cd -- "$here/../.." && pwd)
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT HUP INT TERM

clang --target=x86_64-unknown-elf -ffreestanding -c \
  "$here/Probe.S" -o "$out/Probe.o"
clang --target=x86_64-unknown-elf -ffreestanding -c \
  "$root/Sources/TarwinArchX64Asm/Entry.S" -o "$out/Entry.o"
ld.lld "$out/Probe.o" "$out/Entry.o" -o "$out/context-switch-probe"

set +e
"$out/context-switch-probe" >"$out/probe.log" 2>&1
status=$?
set -e
cat "$out/probe.log"
if [ "$status" -ne 0 ]; then
  echo "x64 context-switch probe exited with status $status" >&2
  exit 1
fi
grep -Fx 'X64-CONTEXT-SWITCH-EXACT' "$out/probe.log" >/dev/null

echo "x64 machine context: exact two-context ping-pong passed"
