#!/bin/sh
# Tarwin section 8.1: hold this package, compiled as the kernel compiles it
# (Embedded Swift for rv64, where the hosted stand-ins for the privileged
# routines are conditioned out), to the kernel profile: TARWIN-K0001 context discipline, TARWIN-K0003
# unsafe invariants, the floating-point rule and the recursion bound. kcore's
# SIL is given too, so a call into kcore is checked against kcore's declared
# contexts. `kcore/tests/check-kernel-profile.sh` proves the tool's refusals.
set -eu

here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
. "$here/rv64-clang.sh"
root=$(CDPATH= cd -- "$here/.." && pwd)
kcore=$(CDPATH= cd -- "$root/../kcore" && pwd)
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT HUP INT TERM
mkdir "$out/object"

if [ -n "${TARWIN_KERNEL_CHECK_TOOL:-}" ]; then
  tool=$TARWIN_KERNEL_CHECK_TOOL
else
  scratch=${TARWIN_KERNEL_CHECK_SCRATCH:-$out/build}
  nice -n 10 swift build -j 2 --package-path "$kcore" --scratch-path "$scratch" \
    --product tarwin-kernel-check >"$out/build.log" 2>&1 || { cat "$out/build.log"; exit 1; }
  tool=$(swift build --package-path "$kcore" --scratch-path "$scratch" --show-bin-path)/tarwin-kernel-check
fi

silgen() { # module, extra swiftc arguments..., sources
  module=$1; shift
  nice -n 10 swiftc -wmo -parse-as-library -target riscv64-none-none-eabi \
    -enable-experimental-feature Embedded -enable-experimental-feature Extern \
    -enable-experimental-feature RawLayout -enable-builtin-module -strict-memory-safety \
    -module-name "$module" -emit-silgen -Xllvm -sil-print-debuginfo "$@" \
    -o "$out/$module.sil" 2>"$out/$module.log" || { cat "$out/$module.log" >&2; exit 1; }
}

silgen KCore -emit-module -emit-module-path "$out/KCore.swiftmodule" "$kcore"/Sources/KCore/*.swift
silgen TarwinArchRv64 -I "$out" "$root"/Sources/TarwinArchRv64/*.swift
# Strict memory safety makes the compiler demand `unsafe` on every unsafe
# construct, so a warning here is an unmarked one TARWIN-K0003 could not see.
if grep -F 'StrictMemorySafety' "$out/TarwinArchRv64.log" >/dev/null; then
  cat "$out/TarwinArchRv64.log" >&2
  echo "TarwinArchRv64 has unsafe constructs not marked \`unsafe\`" >&2
  exit 1
fi

set --
for file in "$root"/Sources/TarwinArchRv64/*.swift; do set -- "$@" --source "$file"; done
"$tool" --module KCore --sil "$out/KCore.sil" \
  --module TarwinArchRv64 --sil "$out/TarwinArchRv64.sil" "$@"
# Rules 2 and 4 on the machine code: compiled the way a kernel object is
# (no F, D or V extension and the integer calling convention, no implicit
# allocation), no instruction names a floating-point or vector register, and
# there are no unwind tables. With F and D the compiler may keep values in
# floating-point registers, which would corrupt the interrupted thread's
# state; the trap frame saves them only on the way in from user mode.
object() { # module, extra swiftc arguments..., sources
  module=$1; shift
  nice -n 10 swiftc -wmo -parse-as-library -target riscv64-none-none-eabi \
    -enable-experimental-feature Embedded -enable-experimental-feature Extern \
    -enable-experimental-feature RawLayout -enable-builtin-module \
    -Osize -no-allocations -Xcc -march=rv64imac_zicsr_zicfilp1p0 -Xcc -mabi=lp64 \
    -Xcc -menable-experimental-extensions -Xcc -fcf-protection=branch \
    -Xcc -mcf-branch-label-scheme=unlabeled \
    -Xllvm -enable-machine-outliner=never \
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
    | grep -E '(^|[[:space:],(])(f[tsa][0-9]+|v[0-9]+)([ ,)]|$)|^(f[rs](csr|rm|flags)|vset[a-z]*)[[:space:]]' \
      >"$out/$module.fp" || true
  if [ -s "$out/$module.fp" ]; then
    head -n 20 "$out/$module.fp" >&2
    echo "$module uses floating-point or vector registers" >&2
    exit 1
  fi
  if llvm-objdump -h "$out/$module.o" | grep -E '\.eh_frame|\.gcc_except_table' >/dev/null; then
    echo "$module was built with unwind tables" >&2
    exit 1
  fi
}
# Section 25.2 (forward-edge integrity) on the machine code: with Zicfilp
# landing-pad enforcement on in S-mode, a function reached by an indirect
# call or jump faults unless its first instruction is `lpad`. Every function
# another object can name must therefore start with one. Functions local to
# the object are left to the compiler, which omits the pad only where every
# caller is a direct branch it can see (outlined fragments, merged bodies).
# The machine outliner is off: at -Osize it moves a whole small function,
# landing pad included, into an outlined body and leaves the entry as a
# plain jump, which an indirect caller cannot land on.
# The backward edge (Zicfiss `sspush`/`sspopchk` around a saved return
# address) is not checked here: this Swift compiler does not emit them (see
# decision AR-050 in docs/decisions.md).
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
      if (instruction !~ /^lpad /)
        print name " " instruction
    }' "$out/$module.global" - >"$out/$module.pads"
  if [ ! -s "$out/$module.global" ] || [ -s "$out/$module.pads" ]; then
    head -n 20 "$out/$module.pads" >&2
    echo "$module has functions without an indirect-branch landing pad" >&2
    exit 1
  fi
}
object KCore -emit-module -emit-module-path "$out/object/KCore.swiftmodule" "$kcore"/Sources/KCore/*.swift
object TarwinArchRv64 -I "$out/object" "$root"/Sources/TarwinArchRv64/*.swift
# The whole-link form of rule 2 (`check-image-general-registers.sh`, run on
# a linked kernel) must refuse what it exists to refuse: a function outside
# the listed floating-point routines that touches such state, and a listed
# routine that touches none.
image_check() { # name, assembly on standard input
  name=$1
  cat >"$out/$name.S"
  "$clang" --target=riscv64-unknown-elf -march=rv64imafdcv -mabi=lp64 -c "$out/$name.S" -o "$out/$name.o"
  sh "$here/check-image-general-registers.sh" "$out/$name.o" "$out/image.symbols" >"$out/$name.out" 2>&1
}
printf 'bracket_save\n' >"$out/image.symbols"
image_check image-clean <<'ASM' || { cat "$out/image-clean.out" >&2; echo "the image check refused a conforming image" >&2; exit 1; }
.text
.globl bracket_save
.type bracket_save, @function
bracket_save: fsd fs0, 0(a0)
 ret
.globl ordinary
.type ordinary, @function
ordinary: add a0, a0, a1
 lw s0, 8(a0)
 csrr t0, sstatus
 mv a2, s1
 ret
ASM
for body in 'fmv.d.x fa0, a0' 'fld ft1, 0(a0)' 'fsd fs2, 8(a1)' 'vle8.v v3, (a0)' 'vsetvli t0, a0, e8, m1, ta, ma' 'csrr a0, fcsr' 'csrw vstart, zero' 'fsrm a0'; do
  if image_check image-stranger <<ASM
.text
.globl bracket_save
.type bracket_save, @function
bracket_save: fsd fs0, 0(a0)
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
bracket_save: mv a0, a1
 ret
ASM
then echo "the image check kept an exemption for a routine that touches no such state" >&2; exit 1; fi
echo "rv64 kernel profile holds"
