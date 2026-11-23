#!/bin/sh
# Run the speculative-execution suite (Tarwin.md section 34.1) for the CPU
# model of this machine: a bare-metal x64 guest that looks its processor up
# in the train's mitigation table (section 25.8) and makes a
# bounds-check-bypass attack against a table read with and without the
# kernel's index mask, and a branch-target injection across a process
# switch with and without the prediction barrier.  The attacks need the
# processor itself, so the guest runs under KVM with the host's CPU; without
# KVM it runs emulated and the attack cases report `not-run`.  SPECULATION_REQUIRED=1 makes a run in
# which the attack was not observed fail.  CAPTURE_DIR, when set, receives
# the rows as `speculation-x64.capture`.
set -eu

here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
security=$(CDPATH= cd -- "$here/../.." && pwd)
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT HUP INT TERM

compile="nice -n 10 swiftc -wmo -parse-as-library -target x86_64-unknown-none-elf \
  -enable-experimental-feature Embedded -enable-experimental-feature Extern \
  -O -no-allocations -Xcc -mno-red-zone -Xfrontend -function-sections \
  -Xfrontend -disable-stack-protector -I $out"

clang --target=x86_64-unknown-none-elf -c "$here/Boot-x64.S" -o "$out/Boot.o"
$compile -module-name TarwinSecurity \
  -emit-module -emit-module-path "$out/TarwinSecurity.swiftmodule" \
  "$security/Sources/TarwinSecurity"/*.swift -c -o "$out/Security.o"
$compile -module-name SpeculationExecutionProbe "$here/Probe.swift" -c -o "$out/Probe.o"

cat >"$out/layout.ld" <<'LAYOUT'
ENTRY(_start)
PHDRS { entry PT_LOAD FLAGS(5); data PT_LOAD FLAGS(6); note PT_NOTE FLAGS(4); }
SECTIONS {
  . = 0x100000;
  .note.Xen : { KEEP(*(.note.Xen)) } :entry :note
  .text : { KEEP(*(.text.boot)) *(.text .text.*) } :entry
  .rodata : { *(.rodata .rodata.*) } :entry
  . = ALIGN(4096);
  .data : { *(.data .data.*) *(.got .got.*) } :data
  .bss : { *(.bss .bss.*) *(COMMON) } :data
  /DISCARD/ : { *(.swift_modhash) *(.comment) *(.eh_frame*) }
}
LAYOUT
ld.lld --gc-sections -z max-page-size=4096 -T "$out/layout.ld" \
  "$out/Boot.o" "$out/Probe.o" "$out/Security.o" -o "$out/probe.elf"

if [ "$(uname -m)" = x86_64 ] && [ -w /dev/kvm ]; then
  machine="-accel kvm -cpu host"
else
  machine="-accel tcg -cpu max"
fi
set +e
# shellcheck disable=SC2086
timeout 600s qemu-system-x86_64 $machine -smp 1 -m 128 -display none \
  -nodefaults -monitor none -no-reboot -machine q35 \
  -device isa-debug-exit,iobase=0xf4,iosize=0x04 \
  -serial "file:$out/capture" -kernel "$out/probe.elf" >"$out/qemu.log" 2>&1
status=$?
set -e
tr -d '\r' <"$out/capture" |
  sed -n '/^speculation-\|^not-run	\|^not-attributed	\|^FAIL\|^SPECULATION-EXECUTION-PROBE /p' >"$out/rows"
cat "$out/rows"
if [ "$status" -ne 33 ]; then
  cat "$out/qemu.log" >&2
  echo "x64 speculation execution probe: qemu exited with status $status" >&2
  exit 1
fi
if grep -q '^FAIL' "$out/rows"; then
  echo "x64 speculation execution probe: a case failed" >&2
  exit 1
fi
grep -Fx "SPECULATION-EXECUTION-PROBE x64" "$out/rows" >/dev/null
grep -q '^speculation-model	mitigation-row	' "$out/rows" || {
  echo "x64 speculation execution probe: no CPU model outcome" >&2
  exit 1
}
if [ -n "${CAPTURE_DIR:-}" ]; then
  grep -v '^SPECULATION-EXECUTION-PROBE ' "$out/rows" >"$CAPTURE_DIR/speculation-x64.capture"
fi
observed=$(grep -c '^speculation-' "$out/rows")
skipped=$(grep -c '^not-run	' "$out/rows" || true)
unattributed=$(grep -c '^not-attributed	' "$out/rows" || true)
echo "x64 (${machine#-accel }): $observed outcomes observed on the machine, $skipped cases not run, $unattributed not attributed"
if [ "$skipped" -ne 0 ] && [ "${SPECULATION_REQUIRED:-0}" = 1 ]; then
  echo "x64 speculation execution probe: the attack was not observed" >&2
  exit 1
fi
