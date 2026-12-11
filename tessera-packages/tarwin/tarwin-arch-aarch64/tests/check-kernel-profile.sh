#!/bin/sh
# Tarwin section 8.1: hold this package, compiled as the kernel compiles it
# (Embedded Swift for aarch64, where the EL2 entry glue is not conditioned
# out), to the kernel profile: TARWIN-K0001 context discipline, TARWIN-K0003
# unsafe invariants, the floating-point rule and the recursion bound. kcore's
# SIL is given too, so a call into kcore is checked against kcore's declared
# contexts. `kcore/tests/check-kernel-profile.sh` proves the tool's refusals.
set -eu

here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
root=$(CDPATH= cd -- "$here/.." && pwd)
. "$root/tests/compile-queue.sh"
kcore=$(CDPATH= cd -- "$root/../kcore" && pwd)
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT HUP INT TERM
mkdir "$out/object"

if [ -n "${TARWIN_KERNEL_CHECK_TOOL:-}" ]; then
  tool=$TARWIN_KERNEL_CHECK_TOOL
else
  scratch=${TARWIN_KERNEL_CHECK_SCRATCH:-$out/build}
  aarch64_swiftq_host swift build -j 1 --package-path "$kcore" --scratch-path "$scratch" \
    --product tarwin-kernel-check >"$out/build.log" 2>&1 || { cat "$out/build.log"; exit 1; }
  tool=$(swift build --package-path "$kcore" --scratch-path "$scratch" --show-bin-path)/tarwin-kernel-check
fi

silgen() { # module, extra swiftc arguments..., sources
  module=$1; shift
  aarch64_swiftq_compile swiftc -wmo -parse-as-library -target aarch64-none-none-elf \
    -enable-experimental-feature Embedded -enable-experimental-feature Extern \
    -enable-experimental-feature RawLayout -enable-builtin-module -strict-memory-safety \
    -module-name "$module" -emit-silgen -Xllvm -sil-print-debuginfo "$@" \
    -o "$out/$module.sil" 2>"$out/$module.log" || { cat "$out/$module.log" >&2; exit 1; }
}

silgen KCore -emit-module -emit-module-path "$out/KCore.swiftmodule" "$kcore"/Sources/KCore/*.swift
silgen TarwinArchAarch64 -I "$out" "$root"/Sources/TarwinArchAarch64/*.swift
# Strict memory safety makes the compiler demand `unsafe` on every unsafe
# construct, so a warning here is an unmarked one TARWIN-K0003 could not see.
if grep -F 'StrictMemorySafety' "$out/TarwinArchAarch64.log" >/dev/null; then
  cat "$out/TarwinArchAarch64.log" >&2
  echo "TarwinArchAarch64 has unsafe constructs not marked \`unsafe\`" >&2
  exit 1
fi

set --
for file in "$root"/Sources/TarwinArchAarch64/*.swift; do set -- "$@" --source "$file"; done
"$tool" --module KCore --sil "$out/KCore.sil" \
  --module TarwinArchAarch64 --sil "$out/TarwinArchAarch64.sil" "$@"
# Rules 2 and 4 on the machine code: compiled the way a kernel object is
# (general-purpose registers only, no implicit allocation), no instruction
# names a floating-point or vector register, and there are no unwind tables.
# Without the register restriction the compiler zeroes buffers through NEON
# registers, which would corrupt the interrupted thread's vector state.
object() { # module, extra swiftc arguments..., sources
  module=$1; shift
  aarch64_swiftq_compile swiftc -wmo -parse-as-library -target aarch64-none-none-elf \
    -enable-experimental-feature Embedded -enable-experimental-feature Extern \
    -enable-experimental-feature RawLayout -enable-builtin-module \
    -Osize -no-allocations -Xcc -mgeneral-regs-only -Xcc -mbranch-protection=standard \
    -Xfrontend -disable-stack-protector \
    -module-name "$module" "$@" -c -o "$out/$module.o" 2>"$out/$module.object.log" \
    || { cat "$out/$module.object.log" >&2; exit 1; }
  object_is_general_only "$module"
  object_has_landing_pads "$module"
}
object_is_general_only() { # module
  module=$1
  aarch64_swiftq_compile llvm-objdump -d --no-show-raw-insn "$out/$module.o" \
    | awk -F'\t' 'NF >= 3 { print $2 "\t" $3 }' | sed 's/<[^>]*>//g' \
    | grep -E '(^|[[:space:],[{(])[vqdshbz][0-9]+([] ,.})]|$)' >"$out/$module.fp" || true
  if [ -s "$out/$module.fp" ]; then
    head -n 20 "$out/$module.fp" >&2
    echo "$module uses floating-point or vector registers" >&2
    exit 1
  fi
  if aarch64_swiftq_compile llvm-objdump -h "$out/$module.o" | grep -E '\.eh_frame|\.gcc_except_table' >/dev/null; then
    echo "$module was built with unwind tables" >&2
    exit 1
  fi
}
# Section 25.2 (forward- and backward-edge integrity) on the machine code:
# kernel text is mapped guarded, so a function reached by an indirect branch
# faults unless its first instruction is a landing pad, and a function that
# saves its return address signs it. Every function another object can name
# must therefore start with `bti c` or with `paciasp`, which is also a pad.
# Functions local to the object are left to the compiler, which omits the pad
# only where every caller is a direct branch it can see (outlined fragments,
# merged bodies).
object_has_landing_pads() { # module
  module=$1
  aarch64_swiftq_compile llvm-nm --defined-only --extern-only "$out/$module.o" \
    | awk '$2 == "T" || $2 == "W" { print $3 }' >"$out/$module.global"
  aarch64_swiftq_compile llvm-objdump -d --no-show-raw-insn "$out/$module.o" | awk -F'\t' '
    FILENAME != "-" { global[$0] = 1; next }
    /^[0-9a-f]+ <.*>:$/ {
      name = $0; sub(/^[0-9a-f]+ </, "", name); sub(/>:$/, "", name)
      first = (name in global); next
    }
    first && NF >= 2 {
      first = 0
      instruction = $2 " " $3; gsub(/[ ]+/, " ", instruction); sub(/ $/, "", instruction)
      if (instruction != "bti c" && instruction != "bti jc" && instruction != "paciasp")
        print name " " instruction
    }' "$out/$module.global" - >"$out/$module.pads"
  if [ ! -s "$out/$module.global" ] || [ -s "$out/$module.pads" ]; then
    head -n 20 "$out/$module.pads" >&2
    echo "$module has functions without a branch-target landing pad" >&2
    exit 1
  fi
}
object KCore -emit-module -emit-module-path "$out/object/KCore.swiftmodule" "$kcore"/Sources/KCore/*.swift
object TarwinArchAarch64 -I "$out/object" "$root"/Sources/TarwinArchAarch64/*.swift
# The whole-link form of rule 2 (`check-image-general-registers.sh`, run by
# the kernel build) must refuse what it exists to refuse: a function outside
# the listed floating-point routines that names such a register, and a
# listed routine that names none.
image_check() { # name, assembly on standard input
  name=$1
  cat >"$out/$name.S"
  aarch64_swiftq_compile clang --target=aarch64-none-elf -march=armv8.2-a+sve -c "$out/$name.S" -o "$out/$name.o"
  sh "$here/check-image-general-registers.sh" "$out/$name.o" "$out/image.symbols" >"$out/$name.out" 2>&1
}
printf 'bracket_save\n' >"$out/image.symbols"
image_check image-clean <<'ASM' || { cat "$out/image-clean.out" >&2; echo "the image check refused a conforming image" >&2; exit 1; }
.text
.globl bracket_save
.type bracket_save, %function
bracket_save: stp q0, q1, [x0]
 ret
.globl ordinary
.type ordinary, %function
ordinary: add x0, x0, x1
 ldr w2, [x0, #8]
 ret
ASM
for body in 'fmov d0, x0' 'movi v3.16b, #0' 'str z1, [x0]' 'ldr q2, [x1]' 'mrs x0, fpcr'; do
  if image_check image-stranger <<ASM
.text
.globl bracket_save
.type bracket_save, %function
bracket_save: stp q0, q1, [x0]
 ret
.globl ordinary
.type ordinary, %function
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
.type bracket_save, %function
bracket_save: mov x0, x1
 ret
ASM
then echo "the image check kept an exemption for a routine that names no such register" >&2; exit 1; fi
echo "aarch64 kernel profile holds"
