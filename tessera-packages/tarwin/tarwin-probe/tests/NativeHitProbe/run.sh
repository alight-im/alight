#!/bin/sh
# Run compiled probes natively on QEMU for aarch64, x64 and rv64 (Tarwin.md
# section 27): the fixture probes are compiled, verified and linked for the
# ISA by `tarwin-probe-build`, mapped below their helper vector, entered
# through the entry trampoline and checked against real maps; hand-written
# images trap, and the machine's own trap vector resumes each as a failed
# hit. Give one or more of `aarch64`, `x64`, `rv64` to run only those.
set -eu

here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
probe=$(CDPATH= cd -- "$here/../.." && pwd)
tarwin=$(CDPATH= cd -- "$probe/.." && pwd)
. "$tarwin/conformance/swiftq.sh"
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT HUP INT TERM
[ "$#" -gt 0 ] || set -- aarch64 x64 rv64

tarwin_conformance_compile swift build -j 2 --package-path "$probe/compiler" --product tarwin-probe-build >&2
build=$(tarwin_conformance_compile swift build --package-path "$probe/compiler" --show-bin-path)/tarwin-probe-build
fixtures="$probe/compiler/tests/ProbeFrontendTests/Fixtures"

for isa in "$@"; do
  phdrs=
  text=
  rest=
  case "$isa" in
    aarch64)
      triple=aarch64-none-none-elf
      cflags="--target=aarch64-none-elf -mgeneral-regs-only"
      flags="-Xcc -mgeneral-regs-only"
      base=0x40080000 ;;
    x64)
      triple=x86_64-unknown-none-elf
      cflags="--target=x86_64-unknown-none-elf -mno-red-zone"
      flags="-Xcc -mno-red-zone"
      base=0x100000
      phdrs='PHDRS { entry PT_LOAD FLAGS(7); note PT_NOTE FLAGS(4); }'
      text=':entry' rest=':entry' ;;
    rv64)
      triple=riscv64-none-none-eabi
      cflags="--target=riscv64-unknown-elf -march=rv64imac -mabi=lp64 -mno-relax -mcmodel=medany"
      flags="-Xcc -mcmodel=medany"
      base=0x80000000 ;;
    *)
      echo "unknown ISA $isa: use aarch64, x64 or rv64" >&2
      exit 2 ;;
  esac
  work="$out/$isa"
  mkdir "$work"

  # The fixture probes go through verification, exact LLVM lowering, canonical
  # ELF construction and hybrid device signing. The harness embeds the complete
  # Probe.attach wire, never the unsigned convenience text, plus the public key
  # identity emitted by the compile service. The seed is per-run evidence
  # material and never enters either the fixture kernel or this repository.
  dd if=/dev/urandom of="$work/device-seed" bs=32 count=1 2>/dev/null
  emit_array() { # name, file
    echo "static const unsigned char $1[] = {"
    od -An -v -tx1 "$2" | sed 's/ \([0-9a-f][0-9a-f]\)/0x\1,/g'
    echo "};"
  }
  image() { # name, hook, hook-identifier, source
    tarwin_conformance_swiftq "$build" --architecture "$isa" --hook "$2" --kit "$probe/compiler/kit/ProbeKit.swift" \
      --map array:64:8 --map ring:1024:16 --map hash:1024:24 \
      --signed-output "$work/$1.wire" --device-seed "$work/device-seed" \
      --hook-identifier "$3" --train 26.1.1 --hardening minimum \
      --public-keys-output "$work/probe.keys" \
      --output "$work/$1.bin" "$fixtures/$4" >&2
    emit_array "${1}_wire" "$work/$1.wire" >>"$work/images.h"
  }
  image counter tracepoint 1 counter.swift
  image filter packet 2 filter.swift
  head -c 32 "$work/probe.keys" >"$work/ed25519.public"
  tail -c +33 "$work/probe.keys" >"$work/mldsa65.public"
  emit_array probe_ed25519_public_key "$work/ed25519.public" >>"$work/images.h"
  emit_array probe_mldsa65_public_key "$work/mldsa65.public" >>"$work/images.h"
  rm -f "$work/device-seed" "$work/probe.keys" "$work/ed25519.public" "$work/mldsa65.public"

  # shellcheck disable=SC2086
  tarwin_conformance_compile clang $cflags -c "$here/Boot-$isa.S" -o "$work/Boot.o"
  # shellcheck disable=SC2086
  tarwin_conformance_compile clang $cflags -c "$probe/Sources/TarwinProbeEntryAsm/Enter.S" -o "$work/Enter.o"
  # shellcheck disable=SC2086
  tarwin_conformance_compile clang $cflags -O1 -ffreestanding -fno-builtin -I "$work" \
    -c "$here/Support.c" -o "$work/Support.o"

  # The kernel's language and flags for the probe package and what it imports.
  compile_probe_module() {
    # `flags` is the target architecture's word-separated compiler flag list.
    # shellcheck disable=SC2086
    tarwin_conformance_compile swiftc -wmo -parse-as-library -target "$triple" \
      -enable-experimental-feature Embedded -enable-experimental-feature Extern \
      -enable-experimental-feature RawLayout -enable-experimental-feature Volatile \
      -enable-builtin-module -O -no-allocations $flags \
      -Xfrontend -disable-stack-protector -Xfrontend -function-sections -I "$work" "$@"
  }
  objects=
  module() { # name, sources
    name=$1
    shift
    compile_probe_module -module-name "$name" -emit-module \
      -emit-module-path "$work/$name.swiftmodule" "$@" -c -o "$work/$name.o"
    objects="$objects $work/$name.o"
  }
  module TarwinABI "$tarwin"/tarwin-syscall/Sources/TarwinABI/*.swift
  module TarwinSyscall "$tarwin"/tarwin-syscall/Sources/TarwinSyscall/*.swift
  module TarwinObject "$tarwin"/tarwin-object/Sources/TarwinObject/*.swift
  module TarwinSecurity "$tarwin"/tarwin-security/Sources/TarwinSecurity/*.swift
  module TarwinProbe "$probe"/Sources/TarwinProbe/*.swift
  module TarwinProbeSecurity "$probe"/Sources/TarwinProbeSecurity/*.swift
  module TarwinProbeEntries "$probe"/Sources/TarwinProbeEntries/*.swift
  # Compile the production admission implementation itself. Only its
  # dependency-closed source files enter this bare machine; the rest of the
  # verified package composes kernel object storage and is host/kernel boot
  # surface rather than a dependency of authenticate-then-inspect.
  module TarwinProbeVerified \
    "$probe"/verified/Sources/TarwinProbeVerified/Blake3.swift \
    "$probe"/verified/Sources/TarwinProbeVerified/Verification.swift \
    "$probe"/verified/Sources/TarwinProbeVerified/StorageLayout.swift \
    "$probe"/verified/Sources/TarwinProbeVerified/TrapRepair.swift \
    "$probe"/verified/Sources/TarwinProbeVerified/CanonicalImage.swift \
    "$probe"/verified/Sources/TarwinProbeVerified/Admission.swift
  module NativeHitProbe "$here/Probe.swift"

  cat >"$work/layout.ld" <<LAYOUT
ENTRY(_start)
$phdrs
SECTIONS {
  . = $base;
  .note.Xen : { KEEP(*(.note.Xen)) } $text ${phdrs:+:note}
  .text : { KEEP(*(.text.boot)) *(.text .text.*) } $text
  .rodata : { *(.rodata .rodata.*) *(.srodata .srodata.*) } $text
  .data : { *(.data .data.*) *(.sdata .sdata.*) *(.got .got.*) } $rest
  .bss : { *(.bss .bss.*) *(.sbss .sbss.*) *(COMMON) } $rest
  /DISCARD/ : { *(.swift_modhash) *(.comment) *(.eh_frame*) *(.note.GNU-stack) }
}
LAYOUT
  # shellcheck disable=SC2086
  tarwin_conformance_compile ld.lld --gc-sections -T "$work/layout.ld" \
    "$work/Boot.o" "$work/Enter.o" "$work/Support.o" \
    $objects -o "$work/probe.elf"

  log="$work/capture"
  set +e
  case "$isa" in
    aarch64)
      timeout 300s qemu-system-aarch64 -machine virt -cpu max -accel tcg -smp 1 -m 128M \
        -nodefaults -nographic -serial none -monitor none -kernel "$work/probe.elf" \
        -semihosting-config enable=on,target=native >"$log" 2>&1
      status=$?
      expected=0 ;;
    rv64)
      timeout 300s qemu-system-riscv64 -machine virt -cpu max -accel tcg -smp 1 -m 128M \
        -nodefaults -nographic -serial stdio -monitor none -bios none \
        -kernel "$work/probe.elf" >"$log" 2>&1
      status=$?
      expected=0 ;;
    x64)
      timeout 300s qemu-system-x86_64 -accel tcg -cpu max -smp 1 -m 128 -display none \
        -nodefaults -monitor none -no-reboot -machine q35 \
        -device isa-debug-exit,iobase=0xf4,iosize=0x04 \
        -serial "file:$log" -kernel "$work/probe.elf" >"$work/qemu.log" 2>&1
      status=$?
      expected=33 ;;
  esac
  set -e
  tr -d '\r' <"$log"
  if [ "$status" -ne "$expected" ]; then
    echo "$isa native hit probe: qemu exited with status $status" >&2
    exit 1
  fi
  if tr -d '\r' <"$log" | grep -q '^FAIL'; then
    echo "$isa native hit probe: a check failed" >&2
    exit 1
  fi
  tr -d '\r' <"$log" | grep -Fx "NATIVE-HIT-PROBE $isa" >/dev/null
  echo "$isa: signed compiled probes ran against real maps; trapped hits failed and unwound"
  if [ "$isa" = rv64 ]; then
    if tr -d '\r' <"$log" | grep -Fx "NATIVE-HIT-SHADOW-LIVE" >/dev/null; then
      echo "rv64: hits ran with a live Zicfiss shadow stack, balanced across trapped hits"
    elif tr -d '\r' <"$log" | grep -Fx "NATIVE-HIT-SHADOW-ABSENT" >/dev/null; then
      echo "rv64: no shadow-stack extension on this machine; shadow evidence not claimed"
    else
      echo "rv64 native hit probe: the machine reported neither shadow state" >&2
      exit 1
    fi
  fi
done
