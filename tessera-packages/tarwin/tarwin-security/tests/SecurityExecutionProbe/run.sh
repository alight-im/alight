#!/bin/sh
# Run the security suite (Tarwin.md section 34.1) on QEMU for aarch64, x64
# and rv64: the attacks of section 25.2 made against the machine's live
# protections, page tables edited through the kernel's gated writer while
# the hardware walks them, and the kernel's protected data stored through
# each architecture's own protected-memory port.  Give one or more of
# `aarch64`, `x64`, `rv64` to run only those.  CAPTURE_DIR, when set,
# receives each ISA's output as `security-<isa>.capture`.
set -eu

here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
security=$(CDPATH= cd -- "$here/../.." && pwd)
tarwin=$(CDPATH= cd -- "$security/.." && pwd)
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT HUP INT TERM
[ "$#" -gt 0 ] || set -- aarch64 x64 rv64

for isa in "$@"; do
  phdrs=
  text=
  rest=
  case "$isa" in
    aarch64)
      triple=aarch64-none-none-elf
      assemble="clang --target=aarch64-none-elf"
      # The image's text is mapped as guarded pages, so every indirect-branch
      # target needs its landing pad.
      flags="-Xcc -mgeneral-regs-only -Xcc -mbranch-protection=standard"
      arch=aarch64 archmodule=TarwinArchAarch64
      entry="$assemble" memory="$assemble"
      upcalls="tarwin_kernel_bootstrap tarwin_kernel_secondary_bootstrap
        tarwin_kernel_thread_exit tarwin_aarch64_exception_dispatch tarwin_aarch64_thread_work"
      base=0x40080000 page=16384 ;;
    x64)
      triple=x86_64-unknown-none-elf
      assemble="clang --target=x86_64-unknown-none-elf"
      flags="-Xcc -mno-red-zone"
      arch=x64 archmodule=TarwinArchX64
      entry="clang --target=x86_64-unknown-elf -ffreestanding" memory="$entry"
      upcalls="tarwin_kernel_bootstrap tarwin_kernel_thread_exit
        tarwin_x64_exception_dispatch tarwin_x64_thread_work"
      base=0x100000 page=4096
      phdrs='PHDRS { entry PT_LOAD FLAGS(5); data PT_LOAD FLAGS(6); note PT_NOTE FLAGS(4); }'
      text=':entry' rest=':data' ;;
    rv64)
      triple=riscv64-none-none-eabi
      assemble="clang --target=riscv64-unknown-elf -march=rv64imac -mabi=lp64 -mno-relax"
      flags="-Xcc -mcmodel=medany"
      arch=rv64 archmodule=TarwinArchRv64
      entry="clang --target=riscv64-unknown-elf -march=rv64imafdc -mabi=lp64 -mno-relax
        -menable-experimental-extensions"
      memory="clang --target=riscv64-unknown-elf -march=rv64i -mabi=lp64 -mno-relax
        -menable-experimental-extensions"
      upcalls="tarwin_kernel_bootstrap tarwin_kernel_thread_exit
        tarwin_rv64_exception_dispatch tarwin_rv64_thread_work"
      base=0x80200000 page=4096 ;;
    *)
      echo "unknown ISA $isa: use aarch64, x64 or rv64" >&2
      exit 2 ;;
  esac
  work="$out/$isa"
  mkdir "$work"
  # The kernel's flags: frames with stack buffers are protected.
  compile="nice -n 10 swiftc -wmo -parse-as-library -target $triple \
    -enable-experimental-feature Embedded -enable-experimental-feature Extern \
    -enable-experimental-feature RawLayout -enable-builtin-module \
    -O -no-allocations $flags -Xfrontend -function-sections -I $work"

  $assemble -c "$here/Boot-$isa.S" -o "$work/Boot.o"
  portsasm=
  if [ "$isa" = aarch64 ]; then
    $assemble -c "$security/ports/Sources/TarwinSecurityPortsAsm/Aarch64ProcessSigner.S" \
      -o "$work/ProcessSigner.o"
    $assemble -c "$security/ports/Sources/TarwinSecurityPortsAsm/Aarch64PermissionOverlay.S" \
      -o "$work/PermissionOverlay.o"
    portsasm="$work/ProcessSigner.o $work/PermissionOverlay.o"
  fi
  $compile -module-name TarwinSecurity \
    -emit-module -emit-module-path "$work/TarwinSecurity.swiftmodule" \
    "$security/Sources/TarwinSecurity"/*.swift \
    "$security/stack-protector/StackProtectorRuntime.swift" -c -o "$work/Security.o"
  $compile -module-name ProtectedFrame "$here/ProtectedFrame.swift" -c -o "$work/Frame.o"
  # The protected-data suite runs the kernel's own ports: the architecture
  # package's instructions under TarwinSecurityPorts and TarwinSecurityKernel.
  $entry -c "$tarwin/tarwin-arch-$arch/Sources/${archmodule}Asm/Entry.S" -o "$work/Entry.o"
  $memory -c "$tarwin/tarwin-arch-$arch/Sources/${archmodule}Asm/Memory.S" -o "$work/Memory.o"
  module() { # name, sources
    name=$1
    shift
    $compile -module-name "$name" -emit-module \
      -emit-module-path "$work/$name.swiftmodule" "$@" -c -o "$work/$name.o"
  }
  module KCore "$tarwin"/kcore/Sources/KCore/*.swift
  module TarwinSecurityKernel "$security"/security-kernel/Sources/TarwinSecurityKernel/*.swift
  module "$archmodule" "$tarwin/tarwin-arch-$arch/Sources/$archmodule"/*.swift
  module TarwinSecurityPorts "$security"/ports/Sources/TarwinSecurityPorts/*.swift
  # The kernel upcalls of the entry assembly, which the probe never takes.
  unreached=
  for upcall in $upcalls; do
    unreached="$unreached --defsym=$upcall=probe_unreached"
  done
  # probe_main is live while the guard is installed, as the kernel's boot
  # entry routine is; unlike it, probe_main returns.
  $compile -Xfrontend -disable-stack-protector \
    -module-name SecurityExecutionProbe "$here/Probe.swift" -c -o "$work/Probe.o"

  # Code, constants, data, the table pool, the gate's alias table, the user
  # pages, the two protected runs and the ports' own state each start on
  # their own page, so each gets its own permissions.  The pool and the
  # pages after it are plain zeroed memory.
  cat >"$work/layout.ld" <<LAYOUT
ENTRY(_start)
$phdrs
SECTIONS {
  . = $base;
  probe_text_start = .;
  .note.Xen : { KEEP(*(.note.Xen)) } $text ${phdrs:+:note}
  .text : { KEEP(*(.text.boot)) *(.text .text.*) } $text
  . = ALIGN($page);
  probe_text_end = .;
  .rodata : { *(.rodata .rodata.*) *(.srodata .srodata.*) } $text
  . = ALIGN($page);
  probe_rodata_end = .;
  .data : { *(.data .data.*) *(.sdata .sdata.*) *(.got .got.*) } $rest
  .bss : { *(.bss .bss.*) *(.sbss .sbss.*) *(COMMON) } $rest
  . = ALIGN($page);
  probe_data_end = .;
  probe_tables_start = .;
  . += 24 * $page;
  probe_tables_end = .;
  probe_alias_table = .;
  . += $page;
  probe_user_data = .;
  . += $page;
  probe_user_code = .;
  . += $page;
  probe_spare = .;
  . += $page;
  probe_shadow_stack = .;
  . += $page;
  probe_protected = .;
  . += 3 * $page;
  probe_keyed = .;
  . += 3 * $page;
  probe_port_state = .;
  . += $page;
  probe_image_end = .;
  /DISCARD/ : { *(.swift_modhash) *(.comment) *(.eh_frame*) }
}
LAYOUT
  ld.lld --gc-sections -z max-page-size=$page -T "$work/layout.ld" \
    "$work/Boot.o" "$work/Probe.o" "$work/Frame.o" "$work/Security.o" \
    "$work/TarwinSecurityPorts.o" "$work/TarwinSecurityKernel.o" "$work/$archmodule.o" \
    "$work/KCore.o" "$work/Entry.o" "$work/Memory.o" $portsasm $unreached -o "$work/probe.elf"

  log="$work/capture"
  set +e
  case "$isa" in
    aarch64)
      timeout 300s qemu-system-aarch64 \
        -machine virt,gic-version=3,secure=off,virtualization=on \
        -cpu max -accel tcg -smp 1 -m 128M -nodefaults -nographic \
        -serial none -monitor none -kernel "$work/probe.elf" \
        -semihosting-config enable=on,target=native >"$log" 2>&1
      status=$?
      expected=0 ;;
    rv64)
      # Landing pads and shadow stacks, when this QEMU models them; the
      # guest reports the cases as not run when it does not.
      firmware=
      cpu=rv64,zicfilp=on,zicfiss=on,zimop=on,zcmop=on
      timeout 2s qemu-system-riscv64 -machine virt -cpu "$cpu" -accel tcg -S \
        -nodefaults -display none -serial none -monitor none >/dev/null 2>&1
      if [ $? -eq 124 ]; then
        # QEMU's own firmware may predate the SBI calls that arm them.
        $assemble -c "$here/Firmware-rv64.S" -o "$work/Firmware.o"
        ld.lld -e _firmware -Ttext=0x80000000 --defsym=probe_entry=$base \
          "$work/Firmware.o" -o "$work/firmware.elf"
        firmware="-bios $work/firmware.elf"
      else
        cpu=rv64
      fi
      timeout 300s qemu-system-riscv64 -machine virt -cpu "$cpu" -accel tcg -smp 1 -m 128M \
        -nodefaults -nographic -serial stdio -monitor none $firmware \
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
  # On rv64 the firmware's banner precedes the probe's lines and its console
  # ends each line with a carriage return.
  tr -d '\r' <"$log" | sed -n '/^security-\|^not-run	\|^FAIL\|^SECURITY-EXECUTION-PROBE /p' >"$work/rows"
  cat "$work/rows"
  if [ "$status" -ne "$expected" ]; then
    echo "$isa security execution probe: qemu exited with status $status" >&2
    exit 1
  fi
  if grep -q '^FAIL' "$work/rows"; then
    echo "$isa security execution probe: a case failed" >&2
    exit 1
  fi
  grep -Fx "SECURITY-EXECUTION-PROBE $isa" "$work/rows" >/dev/null
  for suite in security-user-memory security-return security-indirect security-stack \
    security-gated-writer security-protected-data; do
    grep -q "^$suite	" "$work/rows" || {
      echo "$isa security execution probe: no $suite outcome" >&2
      exit 1
    }
  done
  if [ -n "${CAPTURE_DIR:-}" ]; then
    grep -v '^SECURITY-EXECUTION-PROBE ' "$work/rows" >"$CAPTURE_DIR/security-$isa.capture"
  fi
  observed=$(grep -c '^security-' "$work/rows")
  skipped=$(grep -c '^not-run	' "$work/rows" || true)
  echo "$isa: $observed outcomes observed on the machine, $skipped cases not run"
done
