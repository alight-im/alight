#!/bin/sh
# Tarwin section 8.3: run the TARWIN-K0002 stack-depth check on linked aarch64
# images. Fixtures with known frames prove the exact depth and each refusal;
# the last case checks the package's own entry assembly as a probe links it.
set -eu

here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
root=$(CDPATH= cd -- "$here/.." && pwd)
. "$root/tests/compile-queue.sh"
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT HUP INT TERM

if [ -n "${TARWIN_STACK_DEPTH_TOOL:-}" ]; then
  tool=$TARWIN_STACK_DEPTH_TOOL
else
  scratch=${TARWIN_STACK_DEPTH_SCRATCH:-$out/build}
  aarch64_swiftq_host swift build -j 1 --package-path "$root" --scratch-path "$scratch" \
    --product tarwin-stack-depth-aarch64 >"$out/build.log" 2>&1 || { cat "$out/build.log"; exit 1; }
  tool=$(swift build --package-path "$root" --scratch-path "$scratch" --show-bin-path)/tarwin-stack-depth-aarch64
fi

fixture() { # name, clang defines...
  name=$1; shift
  aarch64_swiftq_compile clang --target=aarch64-none-elf "$@" -c "$here/StackDepthFixture/Fixture.S" -o "$out/$name.o"
  aarch64_swiftq_compile ld.lld -e _start -Ttext=0x40080000 "$out/$name.o" -o "$out/$name.elf"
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
"$tool" "$out/exact.elf" | grep -F 'stack depth 1088 of 32768 bytes, deepest from _start' >/dev/null

# 80% of 32768 is 26214. A total of 26208 passes and 26224 fails.
fixture edge -DDEEP_FRAME=26144
"$tool" "$out/edge.elf" | grep -F 'stack depth 26208 of' >/dev/null
fixture over -DDEEP_FRAME=26160
refused "$out/over.elf" 'stack depth 26224 bytes from _start exceeds the budget of 26214 bytes'
# The budget follows the stack size.
refused "$out/exact.elf" 'exceeds the budget of 819 bytes' --stack-bytes 1024

# Recursion needs a bound, and the bound multiplies the frame.
fixture recurse -DDEEP_FRAME=1024 -DRECURSE
refused "$out/recurse.elf" 'deep calls itself without an `activations` bound'
printf 'activations deep 3\n' >"$out/recurse.annotations"
"$tool" "$out/recurse.elf" --annotations "$out/recurse.annotations" \
  | grep -F 'stack depth 3136 of' >/dev/null

# So does a call cycle through other functions: every member states its
# bound and the cycle is charged each frame times its bound.
fixture cycle -DDEEP_FRAME=1024 -DCYCLE
refused "$out/cycle.elf" 'is part of a call cycle through other functions without an `activations` bound'
printf 'activations deep 2\n' >"$out/cycle.annotations"
refused "$out/cycle.elf" 'middle is part of a call cycle' --annotations "$out/cycle.annotations"
printf 'activations deep 2\nactivations middle 2\n' >"$out/cycle.annotations"
"$tool" "$out/cycle.elf" --annotations "$out/cycle.annotations" \
  | grep -F 'stack depth 2160 of' >/dev/null

# An annotation may name a function by any symbol at its address.
fixture alias -DDEEP_FRAME=1024 -DRECURSE -DALIAS
printf 'activations deep_alias 3\n' >"$out/alias.annotations"
"$tool" "$out/alias.elf" --annotations "$out/alias.annotations" \
  | grep -F 'stack depth 3136 of' >/dev/null

# A jump table is proven from the image: the compare bounds the index, the
# table is read from read-only memory and every entry lands in the function.
fixture table -DDEEP_FRAME=1024 -DTABLE
"$tool" "$out/table.elf" | grep -F 'stack depth 1088 of' >/dev/null
# An entry that leaves the function, an index nothing compared, a compare of
# half the index register, a table the kernel could write and a branch into
# the sequence past its compare each leave the jump unproven.
for broken in -DTABLE_LAST=4 -DTABLE_UNGUARDED -DTABLE_WIDE_COMPARE \
  -DTABLE_WRITABLE -DTABLE_LANDING; do
  fixture broken -DDEEP_FRAME=1024 -DTABLE "$broken"
  refused "$out/broken.elf" 'switcher makes an indirect jump'
done
printf 'jumps switcher\n' >"$out/table.annotations"
fixture stated -DDEEP_FRAME=1024 -DTABLE -DTABLE_UNGUARDED
"$tool" "$out/stated.elf" --annotations "$out/table.annotations" \
  | grep -F 'stack depth 1088 of' >/dev/null

# An indirect call needs its complete target set.
fixture indirect -DDEEP_FRAME=1024 -DINDIRECT
refused "$out/indirect.elf" 'deep makes an indirect call'
printf 'calls deep leaf  # the only function ever stored in x9\n' >"$out/indirect.annotations"
"$tool" "$out/indirect.elf" --annotations "$out/indirect.annotations" \
  | grep -F 'stack depth 1120 of' >/dev/null
# An annotation for a symbol the image lacks is refused.
printf 'calls deep leaf\nframe renamed 0\n' >"$out/stale.annotations"
refused "$out/indirect.elf" 'annotation names renamed' --annotations "$out/stale.annotations"
refused "$out/exact.o.missing" 'cannot read'

# The package's entry assembly, linked the way the context-switch probe links
# it. Entry.S's own facts come from its annotation file; the probe supplies
# its composition's: where its boot code loads SP and what its threads run.
aarch64_swiftq_compile clang --target=aarch64-none-elf -c "$here/ContextSwitchProbe/Boot.S" -o "$out/Boot.o"
aarch64_swiftq_compile clang --target=aarch64-none-elf -c "$root/Sources/TarwinArchAarch64Asm/Entry.S" -o "$out/Entry.o"
aarch64_swiftq_compile clang --target=aarch64-none-elf -c "$root/Sources/TarwinArchAarch64Asm/Memory.S" -o "$out/Memory.o"
aarch64_swiftq_compile ld.lld -e _start -Ttext=0x40080000 "$out/Boot.o" "$out/Entry.o" "$out/Memory.o" \
  -o "$out/probe.elf"
refused "$out/probe.elf" 'tarwin_vector_common changes the stack pointer'
cat "$root/Sources/TarwinArchAarch64Asm/stack-depth.annotations" >"$out/probe.annotations"
cat "$here/ContextSwitchProbe/stack-depth.annotations" >>"$out/probe.annotations"
"$tool" "$out/probe.elf" --annotations "$out/probe.annotations" | tee "$out/log"
grep -E '^stack depth [0-9]+ of 32768 bytes' "$out/log" >/dev/null
# The memory routines are in that image and needed no annotation: they are
# leaves that leave SP alone.
aarch64_swiftq_compile llvm-nm "$out/probe.elf" | grep -E ' T memcpy$' >/dev/null


# A kernel is linked in the upper half and loaded low (section 6.6), and its
# link script names the physical entry relative to the text section but
# outside it. Such a symbol holds no code and the depth is unchanged.
cat >"$out/high.ld" <<'LAYOUT'
OFFSET = 0xffff800000000000;
ENTRY(physical_start)
SECTIONS {
  . = OFFSET + 0x40080000;
  .text : AT(ADDR(.text) - OFFSET) { *(.text*) }
}
physical_start = _start - OFFSET;
LAYOUT
aarch64_swiftq_compile ld.lld -T "$out/high.ld" "$out/exact.o" -o "$out/high.elf"
aarch64_swiftq_compile llvm-nm "$out/high.elf" | grep -E '^0000000040080000 T physical_start$' >/dev/null
"$tool" "$out/high.elf" | grep -F 'stack depth 1088 of 32768 bytes, deepest from _start' >/dev/null

# Compiled Swift: the live-translation probe is this package and kcore as
# Embedded Swift kernel objects, linked in the upper half with the entry
# assembly. Every Swift function's frame and call is read from the image; the
# probe states only its composition (boot stack, the page it calls into).
sh "$here/LiveTranslationProbe/build.sh" "$out"
refused "$out/live-translation-probe.elf" 'probe_try_call makes an indirect call' \
  --annotations "$root/Sources/TarwinArchAarch64Asm/stack-depth.annotations"
cat "$root/Sources/TarwinArchAarch64Asm/stack-depth.annotations" >"$out/live.annotations"
cat "$here/LiveTranslationProbe/stack-depth.annotations" >>"$out/live.annotations"
"$tool" "$out/live-translation-probe.elf" --annotations "$out/live.annotations" | tee "$out/log"
grep -E '^stack depth [0-9]+ of 32768 bytes' "$out/log" >/dev/null
# The Swift code is in what was measured, not discarded by the link.
aarch64_swiftq_compile llvm-nm "$out/live-translation-probe.elf" | grep -E ' T probe_boot$' >/dev/null
aarch64_swiftq_compile llvm-nm "$out/live-translation-probe.elf" | grep -F 'TarwinArchAarch64' >/dev/null

# The firmware-idle probe links the suspend path: the call that may lose the
# CPU's context, the resume entry and its continuation on the caller's stack.
sh "$here/FirmwareIdleProbe/build.sh" "$out"
cat "$root/Sources/TarwinArchAarch64Asm/stack-depth.annotations" >"$out/idle.annotations"
cat "$here/FirmwareIdleProbe/stack-depth.annotations" >>"$out/idle.annotations"
"$tool" "$out/firmware-idle-probe.elf" --annotations "$out/idle.annotations" | tee "$out/log"
grep -E '^stack depth [0-9]+ of 32768 bytes' "$out/log" >/dev/null
aarch64_swiftq_compile llvm-nm "$out/firmware-idle-probe.elf" | grep -E ' T tarwin_aarch64_cpu_suspend$' >/dev/null
aarch64_swiftq_compile llvm-nm "$out/firmware-idle-probe.elf" | grep -E ' T tarwin_aarch64_suspend_resume_entry$' >/dev/null

echo "aarch64 stack depth: exact fixture depth, 80% boundary and every refusal passed"
