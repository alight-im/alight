#!/bin/sh
# Tarwin section 8.3: run the TARWIN-K0002 stack-depth check on linked x64
# images. Fixtures with known frames prove the exact depth and each refusal;
# the last cases check the package's own entry assembly as a probe links it
# and an image of the package's compiled Swift.
set -eu

here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
. "$here/compile-queue.sh"
root=$(CDPATH= cd -- "$here/.." && pwd)
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT HUP INT TERM

if [ -n "${TARWIN_STACK_DEPTH_TOOL:-}" ]; then
  tool=$TARWIN_STACK_DEPTH_TOOL
else
  scratch=${TARWIN_STACK_DEPTH_SCRATCH:-$out/build}
  x64_swiftq_compile swift build -j 2 --package-path "$root" --scratch-path "$scratch" \
    --product tarwin-stack-depth-x64 >"$out/build.log" 2>&1 || { cat "$out/build.log"; exit 1; }
  tool=$(x64_swiftq_compile swift build --package-path "$root" --scratch-path "$scratch" --show-bin-path)/tarwin-stack-depth-x64
fi

fixture() { # name, clang defines...
  name=$1; shift
  x64_swiftq_compile clang --target=x86_64-unknown-elf "$@" -c "$here/StackDepthFixture/Fixture.S" -o "$out/$name.o"
  x64_swiftq_compile ld.lld -e _start -Ttext=0x200000 "$out/$name.o" -o "$out/$name.elf"
}
refused() { # elf, expected text, tool arguments...
  elf=$1; expected=$2; shift 2
  if "$tool" "$elf" "$@" >"$out/log" 2>&1; then
    echo "stack-depth check accepted $elf" >&2; exit 1
  fi
  grep -F 'error: TARWIN-K0002:' "$out/log" >/dev/null
  grep -F "$expected" "$out/log" >/dev/null || { cat "$out/log" >&2; exit 1; }
}

# Deepest path is _start 16 + middle 56 + deep 16 + 1024; the tail call is
# charged on top of its caller, which can only overstate the depth.
fixture exact -DDEEP_FRAME=1024
"$tool" "$out/exact.elf" | grep -F 'stack depth 1112 of 24576 bytes, deepest from _start' >/dev/null

# 80% of 24576 is 19660. A total of 19656 passes and 19664 fails.
fixture edge -DDEEP_FRAME=19568
"$tool" "$out/edge.elf" | grep -F 'stack depth 19656 of' >/dev/null
fixture over -DDEEP_FRAME=19576
refused "$out/over.elf" 'stack depth 19664 bytes from _start exceeds the budget of 19660 bytes'
# The budget follows the stack size.
refused "$out/exact.elf" 'exceeds the budget of 819 bytes' --stack-bytes 1024

# Recursion needs a bound, and the bound multiplies the frame.
fixture recurse -DDEEP_FRAME=1024 -DRECURSE
refused "$out/recurse.elf" 'deep calls itself without an `activations` bound'
printf 'activations deep 3\n' >"$out/recurse.annotations"
"$tool" "$out/recurse.elf" --annotations "$out/recurse.annotations" \
  | grep -F 'stack depth 3192 of' >/dev/null

# An indirect call needs its complete target set.
fixture indirect -DDEEP_FRAME=1024 -DINDIRECT
refused "$out/indirect.elf" 'deep makes an indirect call'
printf 'calls deep leaf  # the only function ever stored in r9\n' >"$out/indirect.annotations"
"$tool" "$out/indirect.elf" --annotations "$out/indirect.annotations" \
  | grep -F 'stack depth 1152 of' >/dev/null

# A compiler jump table is proven from the linked image: the compare's bound,
# the exact instruction sequence and the read-only table entries. Without the
# guard the same indirect jump still needs an annotation.
fixture jump-table -DDEEP_FRAME=1024 -DJUMPTABLE
"$tool" "$out/jump-table.elf" | grep -F 'stack depth 1112 of 24576 bytes, deepest from _start' >/dev/null
fixture jump-table-unguarded -DDEEP_FRAME=1024 -DJUMPTABLE -DJUMPTABLE_UNGUARDED
refused "$out/jump-table-unguarded.elf" 'tablejump makes an indirect jump'

# An annotation for a symbol the image lacks is refused.
printf 'calls deep leaf\nframe renamed 0\n' >"$out/stale.annotations"
refused "$out/indirect.elf" 'annotation names renamed' --annotations "$out/stale.annotations"
refused "$out/exact.o.missing" 'cannot read'

# The package's entry assembly, linked the way the context-switch probe links
# it. Entry.S's own facts come from its annotation file; the probe supplies
# its composition's: what its entry points reach.
x64_swiftq_compile clang --target=x86_64-unknown-elf -ffreestanding -c "$here/ContextSwitchProbe/Probe.S" -o "$out/Boot.o"
x64_swiftq_compile clang --target=x86_64-unknown-elf -ffreestanding -c "$root/Sources/TarwinArchX64Asm/Entry.S" -o "$out/Entry.o"
x64_swiftq_compile ld.lld -e _start -Ttext=0x200000 "$out/Boot.o" "$out/Entry.o" -o "$out/probe.elf"
refused "$out/probe.elf" 'tarwin_x64_exception_common changes the stack pointer'
cat "$root/Sources/TarwinArchX64Asm/stack-depth.annotations" >"$out/probe.annotations"
cat "$here/ContextSwitchProbe/stack-depth.annotations" >>"$out/probe.annotations"
"$tool" "$out/probe.elf" --annotations "$out/probe.annotations" | tee "$out/log"
grep -E '^stack depth [0-9]+ of 24576 bytes' "$out/log" >/dev/null

# A kernel is linked in the upper half and loaded low (section 6.6), and its
# link script names the physical entry relative to the text section but
# outside it. Such a symbol holds no code and the depth is unchanged.
cat >"$out/high.ld" <<'LAYOUT'
OFFSET = 0xffff800000000000;
ENTRY(physical_start)
SECTIONS {
  . = OFFSET + 0x200000;
  .text : AT(ADDR(.text) - OFFSET) { *(.text*) }
}
physical_start = _start - OFFSET;
LAYOUT
x64_swiftq_compile ld.lld -T "$out/high.ld" "$out/exact.o" -o "$out/high.elf"
llvm-nm "$out/high.elf" | grep -E '^0000000000200000 T physical_start$' >/dev/null
"$tool" "$out/high.elf" | grep -F 'stack depth 1112 of 24576 bytes, deepest from _start' >/dev/null

# Compiled Swift: the live-translation probe is this package and kcore as
# Embedded Swift kernel objects, linked in the upper half with the entry
# assembly. Every Swift function's frame and call is read from the image; the
# probe states only its composition (boot stack, the page it calls into).
sh "$here/LiveTranslationProbe/build.sh" "$out"
refused "$out/live-translation-probe.elf" 'probe_try_call makes an indirect call' \
  --annotations "$root/Sources/TarwinArchX64Asm/stack-depth.annotations"
cat "$root/Sources/TarwinArchX64Asm/stack-depth.annotations" >"$out/live.annotations"
cat "$here/LiveTranslationProbe/stack-depth.annotations" >>"$out/live.annotations"
"$tool" "$out/live-translation-probe.elf" --annotations "$out/live.annotations" | tee "$out/log"
grep -E '^stack depth [0-9]+ of 24576 bytes' "$out/log" >/dev/null
# The Swift code is in what was measured, not discarded by the link.
llvm-nm "$out/live-translation-probe.elf" | grep -E ' T probe_boot$' >/dev/null
llvm-nm "$out/live-translation-probe.elf" | grep -F 'TarwinArchX64' >/dev/null

# The five-level paging probe links the paging-mode switch and its page
# template; both are in what was measured.
sh "$here/FiveLevelPagingProbe/build.sh" "$out"
cat "$root/Sources/TarwinArchX64Asm/stack-depth.annotations" >"$out/five.annotations"
cat "$here/FiveLevelPagingProbe/stack-depth.annotations" >>"$out/five.annotations"
"$tool" "$out/five-level-paging-probe.elf" --annotations "$out/five.annotations" | tee "$out/log"
grep -E '^stack depth [0-9]+ of 24576 bytes' "$out/log" >/dev/null
llvm-nm "$out/five-level-paging-probe.elf" | grep -E ' T tarwin_x64_enter_five_level$' >/dev/null
llvm-nm "$out/five-level-paging-probe.elf" | grep -E ' [Tt] tarwin_x64_five_level_switch_64$' >/dev/null

# The MONITOR/MWAIT probe links the idle wait and the kernel's exception
# path under it; the wait routine is in what was measured.
sh "$here/MonitorWaitProbe/build.sh" "$out"
cat "$root/Sources/TarwinArchX64Asm/stack-depth.annotations" >"$out/wait.annotations"
cat "$here/MonitorWaitProbe/stack-depth.annotations" >>"$out/wait.annotations"
"$tool" "$out/monitor-wait-probe.elf" --annotations "$out/wait.annotations" | tee "$out/log"
grep -E '^stack depth [0-9]+ of 24576 bytes' "$out/log" >/dev/null
llvm-nm "$out/monitor-wait-probe.elf" | grep -E ' T tarwin_x64_monitor_wait$' >/dev/null

# The idle-wait probe links the halt and port waits the same way.
sh "$here/IdleWaitProbe/build.sh" "$out"
cat "$root/Sources/TarwinArchX64Asm/stack-depth.annotations" >"$out/idle.annotations"
cat "$here/IdleWaitProbe/stack-depth.annotations" >>"$out/idle.annotations"
"$tool" "$out/idle-wait-probe.elf" --annotations "$out/idle.annotations" | tee "$out/log"
grep -E '^stack depth [0-9]+ of 24576 bytes' "$out/log" >/dev/null
llvm-nm "$out/idle-wait-probe.elf" | grep -E ' T tarwin_x64_halt_wait$' >/dev/null
llvm-nm "$out/idle-wait-probe.elf" | grep -E ' T tarwin_x64_port_wait$' >/dev/null

# The machine-check probe links the machine-check path under vector 18.
sh "$here/MachineCheckProbe/build.sh" "$out"
cat "$root/Sources/TarwinArchX64Asm/stack-depth.annotations" >"$out/check.annotations"
cat "$here/MachineCheckProbe/stack-depth.annotations" >>"$out/check.annotations"
"$tool" "$out/machine-check-probe.elf" --annotations "$out/check.annotations" | tee "$out/log"
grep -E '^stack depth [0-9]+ of 24576 bytes' "$out/log" >/dev/null

# The hard-lockup probe links the performance-counter NMI path under vector 2.
sh "$here/HardLockupProbe/build.sh" "$out"
cat "$root/Sources/TarwinArchX64Asm/stack-depth.annotations" >"$out/lockup.annotations"
cat "$here/HardLockupProbe/stack-depth.annotations" >>"$out/lockup.annotations"
"$tool" "$out/hard-lockup-probe.elf" --annotations "$out/lockup.annotations" | tee "$out/log"
grep -E '^stack depth [0-9]+ of 24576 bytes' "$out/log" >/dev/null

# The kernel floating-point probe links the vector bracket's save and restore
# with the kernel's whole exception path; the bracket entry is in what was
# measured.
sh "$here/KernelFloatingPointProbe/build.sh" "$out"
cat "$root/Sources/TarwinArchX64Asm/stack-depth.annotations" >"$out/fp.annotations"
cat "$here/KernelFloatingPointProbe/stack-depth.annotations" >>"$out/fp.annotations"
"$tool" "$out/kernel-floating-point-probe.elf" --annotations "$out/fp.annotations" | tee "$out/log"
grep -E '^stack depth [0-9]+ of 24576 bytes' "$out/log" >/dev/null
llvm-nm "$out/kernel-floating-point-probe.elf" | grep -F 'TarwinArchX64' >/dev/null

# The AP-trampoline probe links the production secondary-CPU template, its
# real/protected-mode entries excluded as foreign code, and the high-half
# handoff into this probe's composition entry.
sh "$here/APTrampolineProbe/build.sh" "$out"
cat "$root/Sources/TarwinArchX64Asm/stack-depth.annotations" >"$out/ap.annotations"
cat "$here/APTrampolineProbe/stack-depth.annotations" >>"$out/ap.annotations"
"$tool" "$out/ap-trampoline-probe.elf" --annotations "$out/ap.annotations" | tee "$out/log"
grep -E '^stack depth [0-9]+ of 24576 bytes' "$out/log" >/dev/null
llvm-nm "$out/ap-trampoline-probe.elf" | grep -F 'tarwin_x64_ap_trampoline_start' >/dev/null
llvm-nm "$out/ap-trampoline-probe.elf" | grep -F 'probe_secondary_entry' >/dev/null

# The hardware-evidence probe links the production leaf access/dirty
# primitives with the walker's measurement harness; the probe composition is
# in what was measured.
sh "$here/HardwareEvidenceProbe/build.sh" "$out"
cat "$root/Sources/TarwinArchX64Asm/stack-depth.annotations" >"$out/hwev.annotations"
cat "$here/HardwareEvidenceProbe/stack-depth.annotations" >>"$out/hwev.annotations"
"$tool" "$out/hardware-evidence-probe.elf" --annotations "$out/hwev.annotations" | tee "$out/log"
grep -E '^stack depth [0-9]+ of 24576 bytes' "$out/log" >/dev/null
llvm-nm "$out/hardware-evidence-probe.elf" | grep -E ' T probe_main$' >/dev/null
llvm-nm "$out/hardware-evidence-probe.elf" | grep -F 'TarwinArchX64' >/dev/null

# The instruction-meter probe links the production counter evidence and
# measurement primitives the same way.
sh "$here/InstructionMeterProbe/build.sh" "$out"
cat "$root/Sources/TarwinArchX64Asm/stack-depth.annotations" >"$out/meter.annotations"
cat "$here/InstructionMeterProbe/stack-depth.annotations" >>"$out/meter.annotations"
"$tool" "$out/instruction-meter-probe.elf" --annotations "$out/meter.annotations" | tee "$out/log"
grep -E '^stack depth [0-9]+ of 24576 bytes' "$out/log" >/dev/null
llvm-nm "$out/instruction-meter-probe.elf" | grep -E ' T probe_main$' >/dev/null
llvm-nm "$out/instruction-meter-probe.elf" | grep -F 'TarwinArchX64' >/dev/null

# The memory-type probe links the production page-attribute table publication
# and cache-type evidence the same way.
sh "$here/MemoryTypeProbe/build.sh" "$out"
cat "$root/Sources/TarwinArchX64Asm/stack-depth.annotations" >"$out/memtype.annotations"
cat "$here/MemoryTypeProbe/stack-depth.annotations" >>"$out/memtype.annotations"
"$tool" "$out/memory-type-probe.elf" --annotations "$out/memtype.annotations" | tee "$out/log"
grep -E '^stack depth [0-9]+ of 24576 bytes' "$out/log" >/dev/null
llvm-nm "$out/memory-type-probe.elf" | grep -E ' T probe_main$' >/dev/null
llvm-nm "$out/memory-type-probe.elf" | grep -F 'TarwinArchX64' >/dev/null

# The context-switch probe is the production machine-context switch in pure
# entry assembly: no Swift objects, so the measurement proves the whole
# privileged switch path from its composition annotations alone.
x64_swiftq_compile clang --target=x86_64-unknown-elf -ffreestanding -c \
  "$here/ContextSwitchProbe/Boot.S" -o "$out/cswitch-Boot.o"
x64_swiftq_compile clang --target=x86_64-unknown-elf -ffreestanding -c \
  "$root/Sources/TarwinArchX64Asm/Entry.S" -o "$out/cswitch-Entry.o"
x64_swiftq_compile ld.lld -T "$here/ContextSwitchProbe/probe.ld" \
  "$out/cswitch-Boot.o" "$out/cswitch-Entry.o" -o "$out/context-switch-probe.elf"
cat "$root/Sources/TarwinArchX64Asm/stack-depth.annotations" >"$out/cswitch.annotations"
cat "$here/ContextSwitchProbe/stack-depth.annotations" >>"$out/cswitch.annotations"
"$tool" "$out/context-switch-probe.elf" --annotations "$out/cswitch.annotations" | tee "$out/log"
grep -E '^stack depth [0-9]+ of 24576 bytes' "$out/log" >/dev/null
llvm-nm "$out/context-switch-probe.elf" | grep -E ' T tarwin_x64_context_switch$' >/dev/null

echo "x64 stack depth: exact fixture depth, 80% boundary and every refusal passed"
