#!/bin/sh
# Tarwin section 8.1: hold this package, compiled as the kernel compiles it
# (Embedded Swift for x86-64, where the hosted stand-ins for the privileged
# routines are conditioned out), to the kernel profile: TARWIN-K0001 context discipline, TARWIN-K0003
# unsafe invariants, the floating-point rule and the recursion bound. kcore's
# SIL is given too, so a call into kcore is checked against kcore's declared
# contexts. `kcore/tests/check-kernel-profile.sh` proves the tool's refusals.
set -eu

here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
. "$here/compile-queue.sh"
root=$(CDPATH= cd -- "$here/.." && pwd)
kcore=$(CDPATH= cd -- "$root/../kcore" && pwd)
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT HUP INT TERM
mkdir "$out/object"

if [ -n "${TARWIN_KERNEL_CHECK_TOOL:-}" ]; then
  tool=$TARWIN_KERNEL_CHECK_TOOL
else
  scratch=${TARWIN_KERNEL_CHECK_SCRATCH:-$out/build}
  x64_swiftq_compile swift build -j 2 --package-path "$kcore" --scratch-path "$scratch" \
    --product tarwin-kernel-check >"$out/build.log" 2>&1 || { cat "$out/build.log"; exit 1; }
  tool=$(x64_swiftq_compile swift build --package-path "$kcore" --scratch-path "$scratch" --show-bin-path)/tarwin-kernel-check
fi

silgen() { # module, extra swiftc arguments..., sources
  module=$1; shift
  x64_swiftq_compile swiftc -wmo -parse-as-library -target x86_64-unknown-none-elf \
    -enable-experimental-feature Embedded -enable-experimental-feature Extern \
    -enable-experimental-feature RawLayout -enable-builtin-module -strict-memory-safety \
    -module-name "$module" -emit-silgen -Xllvm -sil-print-debuginfo "$@" \
    -o "$out/$module.sil" 2>"$out/$module.log" || { cat "$out/$module.log" >&2; exit 1; }
}

silgen KCore -emit-module -emit-module-path "$out/KCore.swiftmodule" "$kcore"/Sources/KCore/*.swift
silgen TarwinArchX64 -I "$out" "$root"/Sources/TarwinArchX64/*.swift
# Strict memory safety makes the compiler demand `unsafe` on every unsafe
# construct, so a warning here is an unmarked one TARWIN-K0003 could not see.
if grep -F 'StrictMemorySafety' "$out/TarwinArchX64.log" >/dev/null; then
  cat "$out/TarwinArchX64.log" >&2
  echo "TarwinArchX64 has unsafe constructs not marked \`unsafe\`" >&2
  exit 1
fi

set --
for file in "$root"/Sources/TarwinArchX64/*.swift; do set -- "$@" --source "$file"; done
"$tool" --module KCore --sil "$out/KCore.sil" \
  --module TarwinArchX64 --sil "$out/TarwinArchX64.sil" "$@"
# Rules 2 and 4 on the machine code: compiled the way a kernel object is
# (no SSE or MMX, no red zone, no implicit allocation), no instruction names
# an x87, MMX, SSE, AVX or mask register, nothing is stored below the stack
# pointer, and there are no unwind tables. Without the restriction the
# compiler copies and zeroes through XMM registers, which would corrupt the
# interrupted thread's vector state; a red zone would be overwritten by the
# frame the processor pushes on an interrupt taken on the same stack.
object() { # module, extra swiftc arguments..., sources
  module=$1; shift
  x64_swiftq_compile swiftc -wmo -parse-as-library -target x86_64-unknown-none-elf \
    -enable-experimental-feature Embedded -enable-experimental-feature Extern \
    -enable-experimental-feature RawLayout -enable-builtin-module \
    -Osize -no-allocations -Xcc -mno-sse -Xcc -mno-sse2 -Xcc -mno-mmx -Xcc -mno-red-zone \
    -Xcc -fcf-protection=full \
    -Xfrontend -disable-stack-protector \
    -module-name "$module" "$@" -c -o "$out/$module.o" 2>"$out/$module.object.log" \
    || { cat "$out/$module.object.log" >&2; exit 1; }
  object_is_general_only "$module"
  object_has_landing_pads "$module"
}
object_is_general_only() { # module
  module=$1
  llvm-objdump -d --no-show-raw-insn "$out/$module.o" \
    | awk -F'\t' 'NF >= 3 { print $2 "\t" $3 }' | sed 's/<[^>]*>//g' \
    | grep -E '%([xyz]mm[0-9]+|mm[0-7]|st(\([0-7]\))?|k[0-7])([ ,)}]|$)|[ ,]-0x[0-9a-f]+\(%rsp\)' \
      >"$out/$module.fp" || true
  if [ -s "$out/$module.fp" ]; then
    head -n 20 "$out/$module.fp" >&2
    echo "$module uses floating-point or vector registers, or a red zone" >&2
    exit 1
  fi
  if llvm-objdump -h "$out/$module.o" | grep -E '\.eh_frame|\.gcc_except_table' >/dev/null; then
    echo "$module was built with unwind tables" >&2
    exit 1
  fi
}
# Section 25.2 (forward-edge integrity) on the machine code: with CET
# indirect-branch tracking on in supervisor mode, a function reached by an
# indirect call or jump faults unless its first instruction is `endbr64`.
# Every function another object can name must therefore start with one.
# Functions local to the object are left to the compiler, which omits the pad
# only where every caller is a direct branch it can see (outlined fragments,
# merged bodies). The backward edge is the shadow stack, which the processor
# keeps without any instruction in the function.
object_has_landing_pads() { # module
  module=$1
  llvm-nm --defined-only --extern-only "$out/$module.o" \
    | awk '$2 == "T" || $2 == "W" { print $3 }' >"$out/$module.global"
  llvm-objdump -d --no-show-raw-insn "$out/$module.o" | awk -F'\t' '
    FILENAME != "-" { global[$0] = 1; next }
    /^[0-9a-f]+ <.*>:$/ {
      name = $0; sub(/^[0-9a-f]+ </, "", name); sub(/>:$/, "", name)
      first = (name in global); next
    }
    first && NF >= 2 {
      first = 0
      instruction = $2 " " $3; gsub(/[ ]+/, " ", instruction); sub(/ $/, "", instruction)
      if (instruction != "endbr64")
        print name " " instruction
    }' "$out/$module.global" - >"$out/$module.pads"
  if [ ! -s "$out/$module.global" ] || [ -s "$out/$module.pads" ]; then
    head -n 20 "$out/$module.pads" >&2
    echo "$module has functions without an indirect-branch landing pad" >&2
    exit 1
  fi
}
object KCore -emit-module -emit-module-path "$out/object/KCore.swiftmodule" "$kcore"/Sources/KCore/*.swift
object TarwinArchX64 -I "$out/object" "$root"/Sources/TarwinArchX64/*.swift
# The whole-link form of rule 2 (`check-image-general-registers.sh`, run on
# a linked kernel) must refuse what it exists to refuse: a function outside
# the listed floating-point routines that touches such state, and a listed
# routine that touches none.
image_check() { # name, assembly on standard input
  name=$1
  cat >"$out/$name.S"
  x64_swiftq_compile clang --target=x86_64-unknown-elf -c "$out/$name.S" -o "$out/$name.o"
  sh "$here/check-image-general-registers.sh" "$out/$name.o" "$out/image.symbols" >"$out/$name.out" 2>&1
}
printf 'bracket_save\n' >"$out/image.symbols"
image_check image-clean <<'ASM' || { cat "$out/image-clean.out" >&2; echo "the image check refused a conforming image" >&2; exit 1; }
.text
.globl bracket_save
.type bracket_save, @function
bracket_save: xsave64 (%rdi)
 ret
.globl ordinary
.type ordinary, @function
ordinary: addq %rsi, %rdi
 movl 8(%rdi), %eax
 movq %fs:0, %rcx
 movq %rax, %gs:16
 ret
ASM
for body in 'movq %rdi, %xmm0' 'vmovdqa %ymm1, (%rdi)' 'vpxord %zmm2, %zmm2, %zmm2' 'kmovq %k1, %rax' 'movq %mm3, %rax' 'fld %st(1)' 'fninit' 'fxsave64 (%rdi)' 'xrstor64 (%rsi)' 'ldmxcsr (%rdi)'; do
  if image_check image-stranger <<ASM
.text
.globl bracket_save
.type bracket_save, @function
bracket_save: xsave64 (%rdi)
 ret
.globl ordinary
.type ordinary, @function
ordinary: $body
 ret
ASM
  then echo "the image check accepted \`$body\` outside the floating-point routines" >&2; exit 1; fi
  grep -q '^ordinary: ' "$out/image-stranger.out" \
    || { cat "$out/image-stranger.out" >&2; echo "the image check did not name the function using \`$body\`" >&2; exit 1; }
done
if image_check image-stale <<'ASM'
.text
.globl bracket_save
.type bracket_save, @function
bracket_save: movq %rsi, %rax
 ret
ASM
then echo "the image check kept an exemption for a routine that touches no such state" >&2; exit 1; fi
# The trampoline is skipped by the 64-bit reading and read in its own mode:
# conforming 16-bit code is accepted, and an x87 instruction in it is
# refused by that second reading.
legacy_check() { # name, assembly on standard input
  name=$1
  cat >"$out/$name.S"
  x64_swiftq_compile clang --target=x86_64-unknown-elf -c "$out/$name.S" -o "$out/$name.o"
  sh "$here/check-image-general-registers.sh" "$out/$name.o" "$out/image.symbols" "$out/image.modes" >"$out/$name.out" 2>&1
}
printf 'real_entry 16\n' >"$out/image.modes"
legacy_check legacy-clean <<'ASM' || { cat "$out/legacy-clean.out" >&2; echo "the image check refused conforming 16-bit code" >&2; exit 1; }
.text
.globl bracket_save
.type bracket_save, @function
bracket_save: xsave64 (%rdi)
 ret
.code16
.globl real_entry
.type real_entry, @function
real_entry: cli
 movw %cs, %ax
 movw %ax, %ds
 lgdtl 0x68
 hlt
ASM
if legacy_check legacy-stranger <<'ASM'
.text
.globl bracket_save
.type bracket_save, @function
bracket_save: xsave64 (%rdi)
 ret
.code16
.globl real_entry
.type real_entry, @function
real_entry: cli
 fninit
 hlt
ASM
then echo "the image check accepted an x87 instruction in 16-bit code" >&2; exit 1; fi
grep -q '^real_entry: ' "$out/legacy-stranger.out" \
  || { cat "$out/legacy-stranger.out" >&2; echo "the image check did not name the 16-bit function" >&2; exit 1; }
echo "x64 kernel profile holds"
