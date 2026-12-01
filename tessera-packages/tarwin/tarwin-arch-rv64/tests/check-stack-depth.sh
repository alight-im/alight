#!/bin/sh
# Tarwin section 8.3: run the TARWIN-K0002 stack-depth check on linked rv64
# images. Fixtures with known frames prove the exact depth and each refusal;
# the last cases check the package's own entry assembly as a probe links it
# and an image of the package's compiled Swift.
set -eu

here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
. "$here/rv64-clang.sh"
root=$(CDPATH= cd -- "$here/.." && pwd)
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT HUP INT TERM

if [ -n "${TARWIN_STACK_DEPTH_TOOL:-}" ]; then
  tool=$TARWIN_STACK_DEPTH_TOOL
else
  scratch=${TARWIN_STACK_DEPTH_SCRATCH:-$out/build}
  nice -n 10 swift build -j 2 --package-path "$root" --scratch-path "$scratch" \
    --product tarwin-stack-depth-rv64 >"$out/build.log" 2>&1 || { cat "$out/build.log"; exit 1; }
  tool=$(swift build --package-path "$root" --scratch-path "$scratch" --show-bin-path)/tarwin-stack-depth-rv64
fi

fixture() { # name, clang defines...
  name=$1; shift
  "$clang" --target=riscv64-unknown-elf -march=rv64imafdc -menable-experimental-extensions "$@" -c "$here/StackDepthFixture/Fixture.S" -o "$out/$name.o"
  ld.lld -e _start -Ttext=0x80200000 "$out/$name.o" -o "$out/$name.elf"
}
refused() { # elf, expected text, tool arguments...
  elf=$1; expected=$2; shift 2
  if "$tool" "$elf" "$@" >"$out/log" 2>&1; then
    echo "stack-depth check accepted $elf" >&2; exit 1
  fi
  grep -F 'error: TARWIN-K0002:' "$out/log" >/dev/null
  grep -F "$expected" "$out/log" >/dev/null || { cat "$out/log" >&2; exit 1; }
}

# Deepest path is _start 16 + middle 48 + deep 1024; the tail call is charged
# on top of its caller, which can only overstate the depth.
fixture exact -DDEEP_FRAME=1024
"$tool" "$out/exact.elf" | grep -F 'stack depth 1088 of 24576 bytes, deepest from _start' >/dev/null

# 80% of 24576 is 19660. A total of 19648 passes and 19664 fails.
fixture edge -DDEEP_FRAME=19584
"$tool" "$out/edge.elf" | grep -F 'stack depth 19648 of' >/dev/null
fixture over -DDEEP_FRAME=19600
refused "$out/over.elf" 'stack depth 19664 bytes from _start exceeds the budget of 19660 bytes'
# The budget follows the stack size.
refused "$out/exact.elf" 'exceeds the budget of 819 bytes' --stack-bytes 1024

# Recursion needs a bound, and the bound multiplies the frame.
fixture recurse -DDEEP_FRAME=1024 -DRECURSE
refused "$out/recurse.elf" 'deep calls itself without an `activations` bound'
printf 'activations deep 3\n' >"$out/recurse.annotations"
"$tool" "$out/recurse.elf" --annotations "$out/recurse.annotations" \
  | grep -F 'stack depth 3136 of' >/dev/null

# An indirect call needs its complete target set.
fixture indirect -DDEEP_FRAME=1024 -DINDIRECT
refused "$out/indirect.elf" 'deep makes an indirect call'
printf 'calls deep leaf  # the only function ever stored in t2\n' >"$out/indirect.annotations"
"$tool" "$out/indirect.elf" --annotations "$out/indirect.annotations" \
  | grep -F 'stack depth 1120 of' >/dev/null
# An annotation for a symbol the image lacks is refused.
printf 'calls deep leaf\nframe renamed 0\n' >"$out/stale.annotations"
refused "$out/indirect.elf" 'annotation names renamed' --annotations "$out/stale.annotations"
refused "$out/exact.o.missing" 'cannot read'

# A compiler jump table is proven from the image: the unsigned guard bounds
# the index, the table is read from read-only memory and every entry leads to
# an instruction of the function. No annotation is needed, and the jump adds
# no call edge: the depth is _start 16 + dispatch 48.
table() { # name, clang defines...
  name=$1; shift
  "$clang" --target=riscv64-unknown-elf -march=rv64imafdc -menable-experimental-extensions "$@" -c "$here/StackDepthFixture/JumpTable.S" -o "$out/$name.o"
  ld.lld -e _start -Ttext=0x80200000 "$out/$name.o" -o "$out/$name.elf"
}
table table
"$tool" "$out/table.elf" | grep -F 'stack depth 64 of 24576 bytes, deepest from _start' >/dev/null
# Each break in the proof leaves an indirect jump the check refuses: a table
# the kernel could overwrite, an entry that leaves the function, a branch
# that reaches the jump around the guard, a signed guard (a negative index
# passes it) and a guard that admits an index past the entries checked.
for broken in WRITABLE ESCAPES BYPASS SIGNED SHORT; do
  table "table-$broken" "-D$broken"
  refused "$out/table-$broken.elf" 'dispatch makes an indirect jump'
done
# What the image cannot prove can still be stated.
printf 'jumps dispatch\n' >"$out/table.annotations"
"$tool" "$out/table-WRITABLE.elf" --annotations "$out/table.annotations" \
  | grep -F 'stack depth 64 of' >/dev/null

# The package's entry assembly, linked the way the exception-vector probe links
# it. Entry.S's own facts come from its annotation file; the probe supplies
# its composition's: where its boot code loads sp and what its entry points reach.
"$clang" --target=riscv64-unknown-elf -march=rv64imafdc -menable-experimental-extensions -c "$here/ExceptionVectorProbe/Boot.S" -o "$out/Boot.o"
"$clang" --target=riscv64-unknown-elf -march=rv64imafdc -menable-experimental-extensions -c "$root/Sources/TarwinArchRv64Asm/Entry.S" -o "$out/Entry.o"
ld.lld -e _start -Ttext=0x80200000 "$out/Boot.o" "$out/Entry.o" -o "$out/probe.elf"
refused "$out/probe.elf" 'tarwin_rv64_trap_entry changes the stack pointer'
cat "$root/Sources/TarwinArchRv64Asm/stack-depth.annotations" >"$out/probe.annotations"
cat "$here/ExceptionVectorProbe/stack-depth.annotations" >>"$out/probe.annotations"
"$tool" "$out/probe.elf" --annotations "$out/probe.annotations" | tee "$out/log"
grep -E '^stack depth [0-9]+ of 24576 bytes' "$out/log" >/dev/null

# A kernel is linked in the upper half and loaded low (section 6.6), and its
# link script names the physical entry relative to the text section but
# outside it. Such a symbol holds no code and the depth is unchanged.
cat >"$out/high.ld" <<'LAYOUT'
OFFSET = 0xffff800000000000;
ENTRY(physical_start)
SECTIONS {
  . = OFFSET + 0x80200000;
  .text : AT(ADDR(.text) - OFFSET) { *(.text*) }
}
physical_start = _start - OFFSET;
LAYOUT
ld.lld -T "$out/high.ld" "$out/exact.o" -o "$out/high.elf"
llvm-nm "$out/high.elf" | grep -E '^0000000080200000 T physical_start$' >/dev/null
"$tool" "$out/high.elf" | grep -F 'stack depth 1088 of 24576 bytes, deepest from _start' >/dev/null

# Compiled Swift: the live-translation probe is this package and kcore as
# Embedded Swift kernel objects, linked in the upper half with the entry
# assembly. Every Swift function's frame and call is read from the image; the
# probe states only its composition (boot stack, the page it calls into).
sh "$here/LiveTranslationProbe/build.sh" "$out"
refused "$out/live-translation-probe.elf" 'probe_try_call makes an indirect call' \
  --annotations "$root/Sources/TarwinArchRv64Asm/stack-depth.annotations"
cat "$root/Sources/TarwinArchRv64Asm/stack-depth.annotations" >"$out/live.annotations"
cat "$here/LiveTranslationProbe/stack-depth.annotations" >>"$out/live.annotations"
"$tool" "$out/live-translation-probe.elf" --annotations "$out/live.annotations" | tee "$out/log"
grep -E '^stack depth [0-9]+ of 24576 bytes' "$out/log" >/dev/null
# The Swift code is in what was measured, not discarded by the link.
llvm-nm "$out/live-translation-probe.elf" | grep -E ' T probe_boot$' >/dev/null
llvm-nm "$out/live-translation-probe.elf" | grep -F 'TarwinArchRv64' >/dev/null

# The firmware-idle probe links the suspend path: the call that may lose the
# hart, the resume entry and its continuation on the caller's stack.
sh "$here/FirmwareIdleProbe/build.sh" "$out"
cat "$root/Sources/TarwinArchRv64Asm/stack-depth.annotations" >"$out/idle.annotations"
cat "$here/FirmwareIdleProbe/stack-depth.annotations" >>"$out/idle.annotations"
"$tool" "$out/firmware-idle-probe.elf" --annotations "$out/idle.annotations" | tee "$out/log"
grep -E '^stack depth [0-9]+ of 24576 bytes' "$out/log" >/dev/null
llvm-nm "$out/firmware-idle-probe.elf" | grep -E ' T tarwin_rv64_hart_suspend$' >/dev/null
llvm-nm "$out/firmware-idle-probe.elf" | grep -E ' T tarwin_rv64_suspend_resume_entry$' >/dev/null

# The hard-lockup probe links the counter source's Swift: discovery and the
# claim ordering run from the image the tool measures.
sh "$here/HardLockupProbe/build.sh" "$out"
cat "$root/Sources/TarwinArchRv64Asm/stack-depth.annotations" >"$out/lockup.annotations"
cat "$here/HardLockupProbe/stack-depth.annotations" >>"$out/lockup.annotations"
"$tool" "$out/hard-lockup-probe.elf" --annotations "$out/lockup.annotations" | tee "$out/log"
grep -E '^stack depth [0-9]+ of 24576 bytes' "$out/log" >/dev/null
llvm-nm "$out/hard-lockup-probe.elf" | grep -F 'TarwinArchRv64' >/dev/null

echo "rv64 stack depth: exact fixture depth, 80% boundary and every refusal passed"
