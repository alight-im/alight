#!/bin/sh
# Tarwin section 8.1: run the kernel profile check (TARWIN-K0001 context
# discipline, TARWIN-K0003 unsafe invariants, the floating-point rule and
# the recursion bound) on what the compiler emits. A fixture proves each
# refusal; the last case holds kcore itself, built as the kernel builds it,
# to the profile.
set -eu

here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
root=$(CDPATH= cd -- "$here/.." && pwd)
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT HUP INT TERM

if [ -n "${TARWIN_KERNEL_CHECK_TOOL:-}" ]; then
  tool=$TARWIN_KERNEL_CHECK_TOOL
else
  scratch=${TARWIN_KERNEL_CHECK_SCRATCH:-$out/build}
  nice -n 10 swift build -j 2 --package-path "$root" --scratch-path "$scratch" \
    --product tarwin-kernel-check >"$out/build.log" 2>&1 || { cat "$out/build.log"; exit 1; }
  tool=$(swift build --package-path "$root" --scratch-path "$scratch" --show-bin-path)/tarwin-kernel-check
fi

source=$here/KernelProfileFixture/Fixture.swift
fixture() { # name, swiftc defines...
  name=$1; shift
  nice -n 10 swiftc -wmo -parse-as-library -strict-memory-safety -strict-concurrency=complete \
    -module-name Fixture "$@" \
    -emit-silgen -Xllvm -sil-print-debuginfo "$source" -o "$out/$name.sil" 2>"$out/$name.log" \
    || { cat "$out/$name.log" >&2; exit 1; }
}
check() { # name, tool arguments...
  name=$1; shift
  "$tool" --module Fixture --sil "$out/$name.sil" --source "$source" "$@"
}
refused() { # name, code, expected text, tool arguments...
  name=$1; code=$2; expected=$3; shift 3
  if check "$name" "$@" >"$out/log" 2>&1; then
    echo "kernel profile check accepted $name" >&2; exit 1
  fi
  grep -F "error: $code" "$out/log" >/dev/null || { cat "$out/log" >&2; exit 1; }
  grep -F "$expected" "$out/log" >/dev/null || { cat "$out/log" >&2; exit 1; }
  # One broken rule, one diagnostic: nothing else in the fixture is refused.
  [ "$(grep -c 'error:' "$out/log")" = "${count:-1}" ] || { cat "$out/log" >&2; exit 1; }
}

# The fixture as written keeps the profile.
fixture clean
check clean

fixture direct -DDIRECT_CALL
refused direct TARWIN-K0001 "'breaksDirect()' runs in @AnyContext but calls 'sleeps()', which is @Sleepable"

fixture closure -DCLOSURE_CALL
refused closure TARWIN-K0001 "'closure #1 in breaksInClosure(_:)' runs in @AnyContext but calls 'sleeps()'"

fixture passed -DPASSED_CLOSURE
refused passed TARWIN-K0001 "'closure #1 in breaksPassedClosure(_:)' runs in @AnyContext but calls 'sleeps()'"

fixture storedclosure -DSTORED_CLOSURE
refused storedclosure TARWIN-K0001 "runs in @AnyContext but calls 'sleeps()'"

fixture enummemory -DENUM_MEMORY_CLOSURE
refused enummemory TARWIN-K0001 \
  "'closure #1 in breaksEnumMemoryClosure(_:)' runs in @AnyContext but calls 'sleeps()'"

fixture flags -DSLEEPING_FLAGS
refused flags TARWIN-K0001 "'breaksFlags()' runs in @AnyContext but allocates with sleeping flags"

fixture requirement -DREQUIREMENT
refused requirement TARWIN-K0001 "calls requirement 'Lock.lockSleeping', which is @Sleepable"

# A witness of an @AnyContext requirement is held to it. Declaring the
# sleeping witness @AnyContext is refused in its own body instead.
fixture witness -DWITNESS_SLEEPS
refused witness TARWIN-K0001 "'Spin.lockSleeping()' runs in @AnyContext but calls 'sleeps()'"

fixture value -DFUNCTION_VALUE
refused value TARWIN-K0001 "calls a function value whose context is not declared"

# Only a non-escaping parameter carries the caller-side closure proof. An
# escaping parameter is opaque even when the concrete body would be safe.
fixture escapingparameter -DESCAPING_PARAMETER
refused escapingparameter TARWIN-K0001 \
  "'breaksEscapingParameter(_:)' runs in @AnyContext but calls a function value whose context is not declared"

# A property accessor is not its own sleepable root: reaching it from
# @AnyContext code holds the accessor body to that context even when the
# compiler does not mark the accessor transparent.
fixture accessor -DACCESSOR
refused accessor TARWIN-K0001 "'Trap.value.getter' runs in @AnyContext but calls 'sleeps()', which is @Sleepable"

# A C or assembly routine is @AnyContext only when an annotation says so.
fixture c -DC_SYMBOL
refused c TARWIN-K0001 "calls 'fixture_c_routine', which no annotation declares \`anycontext\`"
printf 'anycontext fixture_c_routine  # a leaf that masks nothing and waits for nothing\n' \
  >"$out/c.annotations"
check c --annotations "$out/c.annotations"

# The asserted-context inventory names exactly the evidence debt the
# composition is trusting: here the one annotated foreign routine, and
# nothing when no escape hatch exists at all.
check c --annotations "$out/c.annotations" --emit-context-debt "$out/debt"
grep -Fx 'asserted fixture_c_routine annotation' "$out/debt" >/dev/null || { cat "$out/debt" >&2; exit 1; }
[ "$(wc -l <"$out/debt")" -eq 1 ] || { cat "$out/debt" >&2; exit 1; }
check clean --emit-context-debt "$out/debt-clean"
[ ! -s "$out/debt-clean" ] || { cat "$out/debt-clean" >&2; exit 1; }

# The attribute form of the same debt appears under its own symbol, and the
# profile still holds: asserted context is an audited escape hatch, not a
# violation.
fixture asserted -DASSERTED_CONTEXT
check asserted --emit-context-debt "$out/debt-asserted"
grep -E '^asserted \$s7Fixture12assertedLeafyS2iF semantics$' "$out/debt-asserted" >/dev/null \
  || { cat "$out/debt-asserted" >&2; exit 1; }
printf 'sleepable fixture_c_routine\n' >"$out/bad.annotations"
if check c --annotations "$out/bad.annotations" 2>"$out/log"; then
  echo "kernel profile check accepted a malformed annotation" >&2; exit 1
fi
grep -F 'malformed annotation' "$out/log" >/dev/null

# A Swift function the entry assembly enters where nothing may block (an
# `entry` annotation) declares @AnyContext and is held to it; one entered
# on a thread's own stack is not named and may sleep.
printf 'entry fixture_vector_entry  # the exception vector, interrupts masked\n' \
  >"$out/entry.annotations"
check clean --annotations "$out/entry.annotations"
fixture undeclared -DENTRY_UNDECLARED
check undeclared
refused undeclared TARWIN-K0001 \
  "'vectorEntry(_:)' is entered from assembly as 'fixture_vector_entry', where nothing may block, but does not declare @AnyContext" \
  --annotations "$out/entry.annotations"
fixture entrysleeps -DENTRY_SLEEPS
refused entrysleeps TARWIN-K0001 "'vectorEntry(_:)' runs in @AnyContext but calls 'sleeps()'" \
  --annotations "$out/entry.annotations"
printf 'entry fixture_missing_entry\n' >"$out/missing.annotations"
refused clean TARWIN-K0001 "entry 'fixture_missing_entry' is entered in @AnyContext but no analysed module defines it" \
  --annotations "$out/missing.annotations"

fixture float -DFLOATING_POINT
refused float "'breaksFloatingPoint(_:)'" "uses a floating-point or vector type outside @KernelFloatingPoint"

# Section 12.10 rule 2: the marking is accepted only over a declared bracket
# whose save and restore the marked function itself performs around its use.
# The clean fixture's `scaled(_:)` brackets exactly so; each refusal below
# removes one half of the evidence.
fixture fpbracketless -DFP_BRACKETLESS
refused fpbracketless "'scaled(_:)' is @KernelFloatingPoint" \
  "in a program that declares no complete floating-point bracket"

fixture fpbracket -DFP_NO_BRACKET
count=2 refused fpbracket "'scaled(_:)' is @KernelFloatingPoint but never performs the bracketing lazy save" \
  "never restores the saved user floating-point and vector state"
unset count

fixture fpnosave -DFP_NO_SAVE
refused fpnosave "'scaled(_:)' is @KernelFloatingPoint" "never performs the bracketing lazy save"

fixture fnrestore -DFP_NO_RESTORE
refused fnrestore "'scaled(_:)' is @KernelFloatingPoint" "never restores the saved user floating-point and vector state"

# On compiler-emitted control flow, a path that never uses vector state may
# omit the whole bracket. The vector-using path still must restore before it
# rejoins the common return.
fixture fpconditional -DFP_CONDITIONAL
check fpconditional
fixture fpconditionalnorestore -DFP_CONDITIONAL -DFP_CONDITIONAL_NO_RESTORE
refused fpconditionalnorestore "'conditionallyScaled(_:useFloatingPoint:)' has a control-flow path" \
  "returns without restoring the saved user floating-point and vector state"

fixture recursion -DRECURSION
refused recursion TARWIN-K0002 "'unbounded(_:)' is recursive without a stated depth bound"

fixture recursionone -DRECURSION_LIMIT_ONE
refused recursionone TARWIN-K0002 "'limitedToOne(_:)' is directly recursive with a stated depth bound of one; direct recursion needs a bound above one"

# Forming a local function value does not remove the recursion edge: context
# checking treats the application as indirect, while the closed-world stack
# graph still follows the value's static provenance.
fixture indirectrecursion -DINDIRECT_RECURSION
refused indirectrecursion TARWIN-K0002 "'indirectUnbounded()' is recursive without a stated depth bound"

# A cycle through several functions is valid when every member states a
# bound, including a stated bound of one (KC-026).
fixture mutual -DMUTUAL_RECURSION
check mutual
fixture mutualunbounded -DMUTUAL_RECURSION -DMUTUAL_UNBOUNDED
refused mutualunbounded TARWIN-K0002 \
  "'ping(_:)' is on a call cycle through 2 functions without a stated depth bound"

# A function passed to a helper that invokes the parameter forms a cycle
# through that helper: the helper frame is active while the passed body runs,
# so both members owe a stated bound. The bounded form is accepted.
fixture higherorder -DHIGHER_ORDER_RECURSION
count=2 refused higherorder TARWIN-K0002 \
  "'higherOrderUnbounded()' is on a call cycle through 2 functions without a stated depth bound"
unset count
fixture higherorderbounded -DHIGHER_ORDER_RECURSION_BOUNDED
check higherorderbounded

refused clean TARWIN-K0003 "Unstated.swift:6:3: error: TARWIN-K0003: \`unsafe\` without a comment stating its invariant" \
  --source "$here/KernelProfileFixture/Unstated.swift"

# The stated recursion bounds reach the stack-depth check in its own form.
check clean --emit-activations "$out/activations"
grep -E '^activations \$s7Fixture7bounded[A-Za-z0-9_]* 8$' "$out/activations" >/dev/null

# kcore itself, as the kernel compiles it. Strict memory safety makes the
# compiler demand `unsafe` on every unsafe construct, so a warning here is
# an unmarked one that TARWIN-K0003 could not see.
nice -n 10 swiftc -wmo -parse-as-library -target aarch64-none-none-elf \
  -enable-experimental-feature Embedded -enable-experimental-feature Extern \
  -enable-experimental-feature RawLayout -enable-builtin-module -strict-memory-safety \
  -strict-concurrency=complete \
  -module-name KCore -emit-silgen -Xllvm -sil-print-debuginfo \
  "$root"/Sources/KCore/*.swift -o "$out/kcore.sil" 2>"$out/kcore.log" \
  || { cat "$out/kcore.log" >&2; exit 1; }
if grep -F 'StrictMemorySafety' "$out/kcore.log" >/dev/null; then
  cat "$out/kcore.log" >&2
  echo "kcore has unsafe constructs not marked \`unsafe\`" >&2
  exit 1
fi
set --
for file in "$root"/Sources/KCore/*.swift; do set -- "$@" --source "$file"; done
"$tool" --module KCore --sil "$out/kcore.sil" "$@"
# Rules 2 and 4 on the machine code: compiled the way a kernel object is
# (general-purpose registers only, no implicit allocation), no instruction
# names a floating-point or vector register, and there are no unwind tables.
# Without the register restriction the compiler zeroes buffers through NEON
# registers, which would corrupt the interrupted thread's vector state.
object() { # module, extra swiftc arguments..., sources
  module=$1; shift
  nice -n 10 swiftc -wmo -parse-as-library -target aarch64-none-none-elf \
    -enable-experimental-feature Embedded -enable-experimental-feature Extern \
    -enable-experimental-feature RawLayout -enable-builtin-module \
    -strict-memory-safety -strict-concurrency=complete \
    -Osize -no-allocations -Xcc -mgeneral-regs-only -Xcc -mbranch-protection=standard \
    -Xfrontend -disable-stack-protector \
    -module-name "$module" "$@" -c -o "$out/$module.o" 2>"$out/$module.object.log" \
    || { cat "$out/$module.object.log" >&2; exit 1; }
  object_is_general_only "$module"
  object_has_landing_pads "$module"
}
object_is_general_only() { # module
  module=$1
  # b, h, s, d, q and v are the scalar and SIMD views of the architectural
  # vector registers; z and p are the SVE vector and predicate registers;
  # ZA and ZT0 are SME state; FPCR, FPSR and FPMR are the floating-point
  # control, status and mode state. Read register tokens with alphanumeric
  # boundaries rather than a list of punctuation: an SME slice is printed as
  # `za[w12, 0]`, where the opening bracket is itself the boundary. The
  # FFR access instructions are read as mnemonics too because `setffr`
  # writes that first-fault state without naming a register at all. The
  # vector-length and streaming-mode controls are not scanned: they hold no
  # data of a thread.
  llvm-objdump -d --no-show-raw-insn "$out/$module.o" >"$out/$module.dis" 2>"$out/$module.objdump.log" \
    || { cat "$out/$module.objdump.log" >&2; echo "cannot disassemble $module for aarch64" >&2; exit 1; }
  awk -F'\t' '
    /^[ \t]*[0-9a-f]+:/ {
      mnemonic = tolower($2); gsub(/[ \t]+/, "", mnemonic)
      operands = tolower($3); gsub(/<[^>]*>/, "", operands)
      if (operands ~ /(^|[^a-z0-9_])([vqdshbz][0-9]+|p[0-9]+|za([0-9]+[hv]?)?|zt0|fpcr|fpsr|fpmr)([^a-z0-9_]|$)/ \
          || mnemonic ~ /^(setffr|wrffr|rdffr|rdffrs)$/)
        print $2 "\t" operands
    }' "$out/$module.dis" >"$out/$module.fp"
  if [ -s "$out/$module.fp" ]; then
    head -n 20 "$out/$module.fp" >&2
    echo "$module uses floating-point or vector registers" >&2
    exit 1
  fi
  llvm-objdump -h "$out/$module.o" >"$out/$module.sections" 2>"$out/$module.headers.log" \
    || { cat "$out/$module.headers.log" >&2; echo "cannot read $module sections for aarch64" >&2; exit 1; }
  if grep -E '\.eh_frame|\.gcc_except_table' "$out/$module.sections" >/dev/null; then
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
  llvm-nm --defined-only --extern-only "$out/$module.o" >"$out/$module.nm" 2>"$out/$module.nm.log" \
    || { cat "$out/$module.nm.log" >&2; echo "cannot read $module symbols for aarch64" >&2; exit 1; }
  awk '$2 == "T" || $2 == "W" { print $3 }' "$out/$module.nm" >"$out/$module.global"
  llvm-objdump -d --no-show-raw-insn "$out/$module.o" >"$out/$module.pad-dis" 2>"$out/$module.pad-objdump.log" \
    || { cat "$out/$module.pad-objdump.log" >&2; echo "cannot disassemble $module for aarch64 landing pads" >&2; exit 1; }
  awk -F'\t' '
    NR == FNR { global[$0] = 1; next }
    /^[0-9a-f]+ <.*>:$/ {
      name = $0; sub(/^[0-9a-f]+ </, "", name); sub(/>:$/, "", name)
      first = (name in global); next
    }
    first && NF >= 2 {
      first = 0
      instruction = $2 " " $3; gsub(/[ ]+/, " ", instruction); sub(/ $/, "", instruction)
      if (instruction != "bti c" && instruction != "bti jc" && instruction != "paciasp")
        print name " " instruction
    }' "$out/$module.global" "$out/$module.pad-dis" >"$out/$module.pads"
  if [ ! -s "$out/$module.global" ] || [ -s "$out/$module.pads" ]; then
    head -n 20 "$out/$module.pads" >&2
    echo "$module has functions without a branch-target landing pad" >&2
    exit 1
  fi
}
# The scan sees what the restriction prevents: the same source compiled
# without it is refused.
nice -n 10 swiftc -wmo -parse-as-library -target aarch64-none-none-elf \
  -enable-experimental-feature Embedded -O -module-name VectorZero \
  "$here/KernelProfileFixture/VectorZero.swift" -c -o "$out/VectorZero.o"
if (object_is_general_only VectorZero) 2>/dev/null; then
  echo "vector registers in an unrestricted object were not found" >&2
  exit 1
fi
[ -s "$out/VectorZero.fp" ] \
  || { echo "the aarch64 machine-code scan did not see the unrestricted vector arithmetic" >&2; exit 1; }
if (object_has_landing_pads VectorZero) 2>/dev/null; then
  echo "missing landing pads in an unprotected object were not found" >&2
  exit 1
fi
[ -s "$out/VectorZero.pads" ] \
  || { echo "the aarch64 landing-pad scan did not see the unprotected entries" >&2; exit 1; }
# The scan fixtures are assembled, not compiled: no compile of kernel Swift
# emits them, so the proof that the scan sees them needs hand-written machine
# code. The harness names the Embedded toolchain's clang; outside it the
# compiler's own companion is the clang beside the objects the rest of this
# script inspects.
asm_clang=${TARWIN_EMBEDDED_TOOLCHAIN_CLANG:-clang}

# The scan sees the architectural floating-point and vector state in every
# spelling the restrictions prevent: the scalar and SIMD register views,
# the floating-point control/status/mode registers, SVE vector and predicate
# registers, the first-fault register access instructions (including
# `setffr`, which names no operand), SME ZA and ZT0 state in the bare, the
# numbered-tile and the slice spelling `za[w12, 0]` whose opening bracket a
# punctuation-list scan does not treat as a boundary. Each fixture must be
# refused by the instruction scan, not by the unwind-table half of the rule.
aarch64_scan_fixture() { # name, march, assembly on standard input
  name=$1; march=$2
  cat >"$out/$name.S"
  "$asm_clang" --target=aarch64-unknown-elf -march="$march" -c "$out/$name.S" -o "$out/$name.o" \
    2>"$out/$name.asm.log" || { cat "$out/$name.asm.log" >&2; exit 1; }
  if (object_is_general_only "$name") 2>/dev/null; then
    echo "the aarch64 machine-code scan accepted \`$3\`" >&2; exit 1
  fi
  [ -s "$out/$name.fp" ] \
    || { echo "the aarch64 machine-code scan did not see \`$3\`" >&2; exit 1; }
}
for body in 'fadd d0, d1, d2' 'fadd s0, s1, s2' 'ldr b0, [x0]' \
  'ldr q0, [x0]' 'addv b0, v1.8b' 'mov v0.16b, v1.16b' \
  'dup v2.4s, w3' 'fmov x0, v4.d[1]' 'mrs x0, fpcr' 'msr fpsr, x1'; do
  aarch64_scan_fixture aarch64stranger armv8.5-a "$body" <<ASM
.text
.globl ordinary
.type ordinary, @function
ordinary: $body
 ret
ASM
done
aarch64_scan_fixture aarch64fp16 armv8.5-a+fp16 'fadd h0, h1, h2' <<'ASM'
.text
.globl ordinary
.type ordinary, @function
ordinary: fadd h0, h1, h2
 ret
ASM
aarch64_scan_fixture aarch64fpmr armv9.5-a 'mrs x0, fpmr' <<'ASM'
.text
.globl ordinary
.type ordinary, @function
ordinary: mrs x0, fpmr
 ret
ASM
for body in 'ptrue p2.b' 'mov z5.s, p1/m, z6.s' 'ldr z0, [x0]' \
  'rdffr p0.b' 'rdffrs p3.b, p4/z' 'wrffr p0.b' 'setffr'; do
  aarch64_scan_fixture aarch64sve armv8.5-a+sve "$body" <<ASM
.text
.globl ordinary
.type ordinary, @function
ordinary: $body
 ret
ASM
done
for body in 'zero {za}' 'str za[w12, 0], [x15]' 'zero {zt0}' 'str zt0, [x15]' \
  'zero {za0.d}'; do
  aarch64_scan_fixture aarch64sme armv9.2-a+sve2+sme2 "$body" <<ASM
.text
.globl ordinary
.type ordinary, @function
ordinary: $body
 ret
ASM
done
# A malformed object is evidence of neither a clean scan nor clean sections:
# the object reader's own failure must refuse the module rather than looking
# like two empty scans through a pipeline.
printf 'not an ELF object\n' >"$out/corrupt.o"
if (object_is_general_only corrupt) 2>/dev/null; then
  echo "the aarch64 machine-code scan accepted a malformed object" >&2
  exit 1
fi
[ -s "$out/corrupt.objdump.log" ] \
  || { echo "the aarch64 machine-code scan did not report the malformed object" >&2; exit 1; }
if (object_has_landing_pads corrupt) 2>/dev/null; then
  echo "the aarch64 landing-pad scan accepted a malformed object" >&2
  exit 1
fi
[ -s "$out/corrupt.nm.log" ] \
  || { echo "the aarch64 landing-pad scan did not report the malformed object" >&2; exit 1; }
# The unwind-table half is proven separately: this object is clean to the
# instruction scan, so its refusal can only come from `.eh_frame`.
cat >"$out/unwind.S" <<'ASM'
.text
.globl ordinary
.type ordinary, @function
ordinary:
 mov x0, xzr
 ret
.section .eh_frame,"a",@progbits
.quad 0
ASM
"$asm_clang" --target=aarch64-unknown-elf -c "$out/unwind.S" -o "$out/unwind.o" \
  2>"$out/unwind.asm.log" || { cat "$out/unwind.asm.log" >&2; exit 1; }
if (object_is_general_only unwind) 2>/dev/null; then
  echo "the aarch64 object scan accepted unwind tables" >&2
  exit 1
fi
[ ! -s "$out/unwind.fp" ] \
  || { echo "the aarch64 unwind-table fixture was refused by its instructions" >&2; exit 1; }
cat >"$out/exception.S" <<'ASM'
.text
.globl ordinary
.type ordinary, @function
ordinary:
 mov x0, xzr
 ret
.section .gcc_except_table,"a",@progbits
.quad 0
ASM
"$asm_clang" --target=aarch64-unknown-elf -c "$out/exception.S" -o "$out/exception.o" \
  2>"$out/exception.asm.log" || { cat "$out/exception.asm.log" >&2; exit 1; }
if (object_is_general_only exception) 2>/dev/null; then
  echo "the aarch64 object scan accepted an exception table" >&2
  exit 1
fi
[ ! -s "$out/exception.fp" ] \
  || { echo "the aarch64 exception-table fixture was refused by its instructions" >&2; exit 1; }
object VectorZero "$here/KernelProfileFixture/VectorZero.swift"
object KCore "$root"/Sources/KCore/*.swift

# The same machine-code rules on the other two kernel targets. kcore is the
# standard-library layer of every kernel image, so its objects are held to
# each architecture's register discipline rather than to aarch64's alone: on
# x86-64 no x87, MMX, SSE, AVX or mask register and nothing stored below the
# stack pointer (a red zone would be overwritten by the frame the processor
# pushes on an interrupt taken on the same stack), on rv64 no F, D or V
# extension state under the integer calling convention. Both sections refuse
# unwind tables exactly as the aarch64 section does.
x64_object() { # module, extra swiftc arguments..., sources
  module=$1; shift
  nice -n 10 swiftc -wmo -parse-as-library -target x86_64-unknown-none-elf \
    -enable-experimental-feature Embedded -enable-experimental-feature Extern \
    -enable-experimental-feature RawLayout -enable-builtin-module \
    -strict-memory-safety -strict-concurrency=complete \
    -Osize -no-allocations -Xcc -mno-sse -Xcc -mno-sse2 -Xcc -mno-mmx -Xcc -mno-red-zone \
    -Xcc -fcf-protection=full \
    -Xfrontend -disable-stack-protector \
    -module-name "$module" "$@" -c -o "$out/x64-$module.o" 2>"$out/x64-$module.object.log" \
    || { cat "$out/x64-$module.object.log" >&2; exit 1; }
  x64_object_is_general_only "$module"
  x64_object_has_landing_pads "$module"
}
x64_object_is_general_only() { # module
  module=$1
  # xmm, ymm, zmm: SSE and AVX; mm, st: MMX and x87; k: AVX-512 masks; tmm:
  # AMX tiles. The x87, MXCSR, XSAVE, tile-configuration and AVX vzero
  # instructions touch the same thread state without naming a register —
  # `fninit` has no operands at all — so the mnemonic is read beside the
  # operand list. This is the same rule `check-image-general-registers.sh`
  # applies to a linked kernel.
  # (XCR0 and the XSS register are not that state: they hold no data of a
  # thread.) A store below the stack pointer is the red zone. Static checking
  # cannot prove the index sign of an indexed effective address, so every
  # negative-displacement memory operand based on rsp is fail-closed evidence,
  # not only the unindexed `-0x8(%rsp)` spelling.
  llvm-objdump -d --no-show-raw-insn "$out/x64-$module.o" >"$out/x64-$module.dis" 2>"$out/x64-$module.objdump.log" \
    || { cat "$out/x64-$module.objdump.log" >&2; echo "cannot disassemble $module for x86-64" >&2; exit 1; }
  awk -F'\t' '
    /^[ \t]*[0-9a-f]+:/ {
      mnemonic = $2; gsub(/[ \t]+/, "", mnemonic)
      operands = $3; gsub(/<[^>]*>/, "", operands)
      if (operands ~ /%([xyz]mm[0-9]+|mm[0-7]|tmm[0-7]|st(\([0-7]\))?|k[0-7])([ ,)}]|$)/ \
          || operands ~ /(^|[ ,])-0x[0-9a-f]+\([^)]*%rsp/ \
          || mnemonic ~ /^(f[a-z0-9]+|xsave[a-z0-9]*|xrstor[a-z0-9]*|v?ldmxcsr|v?stmxcsr|emms|ldtilecfg|sttilecfg|tilerelease|vzeroall|vzeroupper)$/)
        print $2 "\t" operands
    }' "$out/x64-$module.dis" >"$out/x64-$module.fp"
  if [ -s "$out/x64-$module.fp" ]; then
    head -n 20 "$out/x64-$module.fp" >&2
    echo "$module uses floating-point or vector registers, or a red zone, for x86-64" >&2
    exit 1
  fi
  llvm-objdump -h "$out/x64-$module.o" >"$out/x64-$module.sections" 2>"$out/x64-$module.headers.log" \
    || { cat "$out/x64-$module.headers.log" >&2; echo "cannot read $module sections for x86-64" >&2; exit 1; }
  if grep -E '\.eh_frame|\.gcc_except_table' "$out/x64-$module.sections" >/dev/null; then
    echo "$module was built with unwind tables for x86-64" >&2
    exit 1
  fi
}
# Section 25.2 (forward-edge integrity) on x86-64: with CET indirect-branch
# tracking on in supervisor mode, a function reached by an indirect call or
# jump faults unless its first instruction is `endbr64`.
x64_object_has_landing_pads() { # module
  module=$1
  llvm-nm --defined-only --extern-only "$out/x64-$module.o" >"$out/x64-$module.nm" 2>"$out/x64-$module.nm.log" \
    || { cat "$out/x64-$module.nm.log" >&2; echo "cannot read $module symbols for x86-64" >&2; exit 1; }
  awk '$2 == "T" || $2 == "W" { print $3 }' "$out/x64-$module.nm" >"$out/x64-$module.global"
  llvm-objdump -d --no-show-raw-insn "$out/x64-$module.o" >"$out/x64-$module.pad-dis" 2>"$out/x64-$module.pad-objdump.log" \
    || { cat "$out/x64-$module.pad-objdump.log" >&2; echo "cannot disassemble $module for x86-64 landing pads" >&2; exit 1; }
  awk -F'\t' '
    NR == FNR { global[$0] = 1; next }
    /^[0-9a-f]+ <.*>:$/ {
      name = $0; sub(/^[0-9a-f]+ </, "", name); sub(/>:$/, "", name)
      first = (name in global); next
    }
    first && NF >= 2 {
      first = 0
      instruction = $2 " " $3; gsub(/[ ]+/, " ", instruction); sub(/ $/, "", instruction)
      if (instruction != "endbr64")
        print name " " instruction
    }' "$out/x64-$module.global" "$out/x64-$module.pad-dis" >"$out/x64-$module.pads"
  if [ ! -s "$out/x64-$module.global" ] || [ -s "$out/x64-$module.pads" ]; then
    head -n 20 "$out/x64-$module.pads" >&2
    echo "$module has functions without an indirect-branch landing pad for x86-64" >&2
    exit 1
  fi
}
# The x86-64 scans see what the restrictions prevent: scalar floating-point
# arithmetic compiled without them names SSE registers, and a compile without
# branch protection carries no landing pad.
nice -n 10 swiftc -wmo -parse-as-library -target x86_64-unknown-none-elf \
  -enable-experimental-feature Embedded -O -module-name X64FloatScale \
  "$here/KernelProfileFixture/FloatScale.swift" -c -o "$out/x64-X64FloatScale.o" 2>"$out/x64-unrestricted.log" \
  || { cat "$out/x64-unrestricted.log" >&2; exit 1; }
if (x64_object_is_general_only X64FloatScale) 2>/dev/null; then
  echo "vector registers in an unrestricted x86-64 object were not found" >&2
  exit 1
fi
[ -s "$out/x64-X64FloatScale.fp" ] \
  || { echo "the x86-64 machine-code scan did not see the unrestricted vector arithmetic" >&2; exit 1; }
nice -n 10 swiftc -wmo -parse-as-library -target x86_64-unknown-none-elf \
  -enable-experimental-feature Embedded -O -module-name X64VectorZero \
  "$here/KernelProfileFixture/VectorZero.swift" -c -o "$out/x64-X64VectorZero.o" 2>>"$out/x64-unrestricted.log" \
  || { cat "$out/x64-unrestricted.log" >&2; exit 1; }
if (x64_object_has_landing_pads X64VectorZero) 2>/dev/null; then
  echo "missing landing pads in an unprotected x86-64 object were not found" >&2
  exit 1
fi
[ -s "$out/x64-X64VectorZero.pads" ] \
  || { echo "the x86-64 landing-pad scan did not see the unprotected entries" >&2; exit 1; }
# The scan also sees what the restrictions prevent in machine code of the
# families a register scan alone cannot reach: an x87 operation names no
# operand register at all (`fninit`), the MXCSR and XSAVE families and the
# tile-configuration instructions name memory or nothing, the vzero
# operations mutate vector state without naming a register, and a red-zone
# store names only the stack pointer — including the unary read-modify-write
# spelling in which that memory operand is first and the indexed spelling
# whose runtime index cannot prove the access stays inside a frame. Each
# assembled fixture must be refused, and the refusal must be the instruction
# scan — the fixtures carry no unwind tables, so an empty scan file would mean
# the refusal came from the wrong half of the rule. The fixtures below cover
# every branch of the scan: each register-view spelling, each mnemonic family
# in both its plain and its VEX or extended forms, and the tile state whose
# only evidence is a tmm operand.
x64_scan_fixture() { # name, description, assembler flags..., assembly on standard input
  name=$1; description=$2; shift 2
  cat >"$out/$name.S"
  "$asm_clang" --target=x86_64-unknown-elf "$@" -c "$out/$name.S" -o "$out/x64-$name.o" 2>"$out/x64-$name.asm.log" \
    || { cat "$out/x64-$name.asm.log" >&2; exit 1; }
  if (x64_object_is_general_only "$name") 2>/dev/null; then
    echo "the x86-64 machine-code scan accepted \`$description\`" >&2; exit 1
  fi
  [ -s "$out/x64-$name.fp" ] \
    || { echo "the x86-64 machine-code scan did not see \`$description\`" >&2; exit 1; }
}
for body in 'fninit' 'fld %st(1)' 'ldmxcsr (%rdi)' 'stmxcsr (%rdi)' \
  'xsave64 (%rdi)' 'xrstor64 (%rsi)' 'emms' 'movq %mm3, %rax' \
  'kmovq %k1, %rax' 'movq %rax, -8(%rsp)' 'incq -8(%rsp)' \
  'movq %rax, -8(%rsp,%rbx)' 'movq %rax, -8(%rsp,%rbx,8)' \
  'vmovdqa %ymm1, (%rdi)' 'vpxord %zmm2, %zmm2, %zmm2'; do
  x64_scan_fixture x64stranger "$body" <<ASM
.text
.globl ordinary
.type ordinary, @function
ordinary: $body
 ret
ASM
done
# The remaining branches of the same scan, each proven by an instruction
# spelled exactly the way the branch is written: the SSE register view the
# compiled fixtures reach only through the compiler's own register choices,
# the VEX spellings of the MXCSR access instructions, the compacted,
# optimized and supervisor XSAVE forms, and the AMX tile state — the
# tile-configuration instructions, which name memory or nothing, a tile-data
# instruction whose only evidence is the tmm operand itself, and both AVX
# registerless vector-state clearing operations.
for body in 'vzeroupper' 'vzeroall'; do
  x64_scan_fixture x64vzero "$body" -mavx <<ASM
.text
.globl ordinary
.type ordinary, @function
ordinary: $body
 ret
ASM
done
for body in 'movaps %xmm1, %xmm0' 'movups %xmm7, (%rdi)'; do
  x64_scan_fixture x64sse "$body" <<ASM
.text
.globl ordinary
.type ordinary, @function
ordinary: $body
 ret
ASM
done
for body in 'vldmxcsr (%rdi)' 'vstmxcsr (%rdi)'; do
  x64_scan_fixture x64vmxcsr "$body" -mavx <<ASM
.text
.globl ordinary
.type ordinary, @function
ordinary: $body
 ret
ASM
done
x64_scan_fixture x64xsavec 'xsavec64 (%rdi)' -mxsavec <<'ASM'
.text
.globl ordinary
.type ordinary, @function
ordinary: xsavec64 (%rdi)
 ret
ASM
x64_scan_fixture x64xsaveopt 'xsaveopt64 (%rdi)' -mxsaveopt <<'ASM'
.text
.globl ordinary
.type ordinary, @function
ordinary: xsaveopt64 (%rdi)
 ret
ASM
x64_scan_fixture x64xrstors 'xrstors64 (%rdi)' -mxsaves <<'ASM'
.text
.globl ordinary
.type ordinary, @function
ordinary: xrstors64 (%rdi)
 ret
ASM
for body in 'ldtilecfg (%rdi)' 'sttilecfg (%rdi)' 'tilerelease' 'tilezero %tmm2'; do
  x64_scan_fixture x64tile "$body" -mamx-tile <<ASM
.text
.globl ordinary
.type ordinary, @function
ordinary: $body
 ret
ASM
done
printf 'not an ELF object\n' >"$out/x64-corrupt.o"
if (x64_object_is_general_only corrupt) 2>/dev/null; then
  echo "the x86-64 machine-code scan accepted a malformed object" >&2
  exit 1
fi
[ -s "$out/x64-corrupt.objdump.log" ] \
  || { echo "the x86-64 machine-code scan did not report the malformed object" >&2; exit 1; }
if (x64_object_has_landing_pads corrupt) 2>/dev/null; then
  echo "the x86-64 landing-pad scan accepted a malformed object" >&2
  exit 1
fi
[ -s "$out/x64-corrupt.nm.log" ] \
  || { echo "the x86-64 landing-pad scan did not report the malformed object" >&2; exit 1; }
cat >"$out/unwind.S" <<'ASM'
.text
.globl ordinary
.type ordinary, @function
ordinary:
 movq %rax, %rbx
 ret
.section .eh_frame,"a",@progbits
.quad 0
ASM
"$asm_clang" --target=x86_64-unknown-elf -c "$out/unwind.S" -o "$out/x64-unwind.o" \
  2>"$out/x64-unwind.asm.log" || { cat "$out/x64-unwind.asm.log" >&2; exit 1; }
if (x64_object_is_general_only unwind) 2>/dev/null; then
  echo "the x86-64 object scan accepted unwind tables" >&2
  exit 1
fi
[ ! -s "$out/x64-unwind.fp" ] \
  || { echo "the x86-64 unwind-table fixture was refused by its instructions" >&2; exit 1; }
cat >"$out/exception.S" <<'ASM'
.text
.globl ordinary
.type ordinary, @function
ordinary:
 movq %rax, %rbx
 ret
.section .gcc_except_table,"a",@progbits
.quad 0
ASM
"$asm_clang" --target=x86_64-unknown-elf -c "$out/exception.S" -o "$out/x64-exception.o" \
  2>"$out/x64-exception.asm.log" || { cat "$out/x64-exception.asm.log" >&2; exit 1; }
if (x64_object_is_general_only exception) 2>/dev/null; then
  echo "the x86-64 object scan accepted an exception table" >&2
  exit 1
fi
[ ! -s "$out/x64-exception.fp" ] \
  || { echo "the x86-64 exception-table fixture was refused by its instructions" >&2; exit 1; }
x64_object X64VectorZero "$here/KernelProfileFixture/VectorZero.swift"
x64_object KCore "$root"/Sources/KCore/*.swift

rv64_object() { # module, extra swiftc arguments..., sources
  module=$1; shift
  nice -n 10 swiftc -wmo -parse-as-library -target riscv64-none-none-eabi \
    -enable-experimental-feature Embedded -enable-experimental-feature Extern \
    -enable-experimental-feature RawLayout -enable-builtin-module \
    -strict-memory-safety -strict-concurrency=complete \
    -Osize -no-allocations -Xcc -march=rv64imac_zicsr_zicfilp1p0 -Xcc -mabi=lp64 \
    -Xcc -menable-experimental-extensions -Xcc -fcf-protection=branch \
    -Xcc -mcf-branch-label-scheme=unlabeled \
    -Xllvm -enable-machine-outliner=never \
    -Xfrontend -disable-stack-protector \
    -module-name "$module" "$@" -c -o "$out/rv64-$module.o" 2>"$out/rv64-$module.object.log" \
    || { cat "$out/rv64-$module.object.log" >&2; exit 1; }
  rv64_object_is_general_only "$module"
  rv64_object_has_landing_pads "$module"
}
rv64_object_is_general_only() { # module
  module=$1
  # Every scalar floating-point instruction of the F, D and Zfa families has
  # a mnemonic starting with `f` — flw and fsd, the arithmetic and conversion
  # families, the fmv moves and the fcsr access forms — while the only
  # integer mnemonics that start the same way are the fence family. The
  # compressed floating-point forms print as `c.f*`. Reading the mnemonic
  # rather than the operand list is deliberate: objdump prints branch
  # targets as bare hex addresses, and a target such as `f4` is
  # indistinguishable from a floating-point register name in an operand
  # scan, so an object-scan operand rule cannot require the ft/fs/fa prefix
  # without missing the plain f0..f31 names and cannot accept them without
  # mistaking control flow for floating point. The vector registers
  # (v0..v31, never a hexadecimal token), the vector-length mutation
  # mnemonics and the per-thread vector configuration, bookkeeping and
  # status CSRs are still read in the operands. `vlenb` is an implementation
  # constant rather than thread state. (sstatus.FS and sstatus.VS are not
  # thread data either: they hold no data of a thread.)
  llvm-objdump -d --no-show-raw-insn "$out/rv64-$module.o" >"$out/rv64-$module.dis" 2>"$out/rv64-$module.objdump.log" \
    || { cat "$out/rv64-$module.objdump.log" >&2; echo "cannot disassemble $module for rv64" >&2; exit 1; }
  awk -F'\t' '
    /^[ \t]*[0-9a-f]+:/ {
      mnemonic = $2; gsub(/[ \t]+/, "", mnemonic)
      operands = $3; gsub(/<[^>]*>/, "", operands)
      if ((mnemonic ~ /^f/ && mnemonic !~ /^fence/) \
          || mnemonic ~ /^c\.f/ \
          || mnemonic ~ /^vset[a-z]*$/ \
          || operands ~ /(^|[ ,(])v[0-9]+([ ,).]|$)/ \
          || operands ~ /(^|[ ,])(fcsr|frm|fflags|vl|vtype|vstart|vxsat|vxrm|vcsr)([ ,]|$)/)
        print $2 "\t" operands
    }' "$out/rv64-$module.dis" >"$out/rv64-$module.fp"
  if [ -s "$out/rv64-$module.fp" ]; then
    head -n 20 "$out/rv64-$module.fp" >&2
    echo "$module uses floating-point or vector registers for rv64" >&2
    exit 1
  fi
  llvm-objdump -h "$out/rv64-$module.o" >"$out/rv64-$module.sections" 2>"$out/rv64-$module.headers.log" \
    || { cat "$out/rv64-$module.headers.log" >&2; echo "cannot read $module sections for rv64" >&2; exit 1; }
  if grep -E '\.eh_frame|\.gcc_except_table' "$out/rv64-$module.sections" >/dev/null; then
    echo "$module was built with unwind tables for rv64" >&2
    exit 1
  fi
}
# Section 25.2 (forward-edge integrity) on rv64: with Zicfilp landing-pad
# enforcement on in S-mode, a function reached by an indirect call or jump
# faults unless its first instruction is `lpad`. The machine outliner is off:
# at -Osize it moves a whole small function, landing pad included, into an
# outlined body and leaves the entry as a plain jump, which an indirect
# caller cannot land on.
rv64_object_has_landing_pads() { # module
  module=$1
  llvm-nm --defined-only --extern-only "$out/rv64-$module.o" >"$out/rv64-$module.nm" 2>"$out/rv64-$module.nm.log" \
    || { cat "$out/rv64-$module.nm.log" >&2; echo "cannot read $module symbols for rv64" >&2; exit 1; }
  awk '$2 == "T" || $2 == "W" { print $3 }' "$out/rv64-$module.nm" >"$out/rv64-$module.global"
  llvm-objdump -d --no-show-raw-insn "$out/rv64-$module.o" >"$out/rv64-$module.pad-dis" 2>"$out/rv64-$module.pad-objdump.log" \
    || { cat "$out/rv64-$module.pad-objdump.log" >&2; echo "cannot disassemble $module for rv64 landing pads" >&2; exit 1; }
  awk -F'\t' '
    NR == FNR { global[$0] = 1; next }
    /^[0-9a-f]+ <.*>:$/ {
      name = $0; sub(/^[0-9a-f]+ </, "", name); sub(/>:$/, "", name)
      first = (name in global); next
    }
    first && NF >= 2 {
      first = 0
      instruction = $2 " " $3; gsub(/[ ]+/, " ", instruction); sub(/ $/, "", instruction)
      if (instruction !~ /^lpad /)
        print name " " instruction
    }' "$out/rv64-$module.global" "$out/rv64-$module.pad-dis" >"$out/rv64-$module.pads"
  if [ ! -s "$out/rv64-$module.global" ] || [ -s "$out/rv64-$module.pads" ]; then
    head -n 20 "$out/rv64-$module.pads" >&2
    echo "$module has functions without an indirect-branch landing pad for rv64" >&2
    exit 1
  fi
}
# The rv64 landing-pad scan sees what the restriction prevents: the same
# source compiled without branch protection carries no `lpad`.
nice -n 10 swiftc -wmo -parse-as-library -target riscv64-none-none-eabi \
  -enable-experimental-feature Embedded -O -module-name Rv64VectorZero \
  -Xcc -march=rv64imac_zicsr -Xcc -mabi=lp64 \
  "$here/KernelProfileFixture/VectorZero.swift" -c -o "$out/rv64-Rv64VectorZero.o" 2>"$out/rv64-unrestricted.log" \
  || { cat "$out/rv64-unrestricted.log" >&2; exit 1; }
if (rv64_object_has_landing_pads Rv64VectorZero) 2>/dev/null; then
  echo "missing landing pads in an unprotected rv64 object were not found" >&2
  exit 1
fi
[ -s "$out/rv64-Rv64VectorZero.pads" ] \
  || { echo "the rv64 landing-pad scan did not see the unprotected entries" >&2; exit 1; }
# The rv64 floating-point scan sees what the integer calling convention
# prevents: scalar floating-point arithmetic, compiled for an rv64 with the
# F and D extensions, names the F registers in the object. The fixture is
# never compiled that way for the kernel; it exists to prove the scan sees
# what the restriction prevents.
nice -n 10 swiftc -wmo -parse-as-library -target riscv64-none-none-eabi \
  -enable-experimental-feature Embedded -O -module-name Rv64FloatScale \
  -Xcc -march=rv64gc -Xcc -mabi=lp64d \
  "$here/KernelProfileFixture/FloatScale.swift" -c -o "$out/rv64-Rv64FloatScale.o" 2>>"$out/rv64-unrestricted.log" \
  || { cat "$out/rv64-unrestricted.log" >&2; exit 1; }
if (rv64_object_is_general_only Rv64FloatScale) 2>/dev/null; then
  echo "floating-point registers in an unrestricted rv64 object were not found" >&2
  exit 1
fi
[ -s "$out/rv64-Rv64FloatScale.fp" ] \
  || { echo "the rv64 machine-code scan did not see the unrestricted floating-point arithmetic" >&2; exit 1; }
# And in machine code of the forms a prefixed-register scan alone cannot
# reach: the plain f0..f31 names carry no ft/fs/fa prefix, the CSR forms
# name no data register at all, and the vector-length instructions are
# mnemonics. Each assembled fixture must be refused by the instruction
# scan, not by the unwind-table half of the rule.
rv64_scan_fixture() { # name, march, assembly on standard input
  name=$1; march=$2
  cat >"$out/$name.S"
  "$asm_clang" --target=riscv64-unknown-elf -march="$march" -c "$out/$name.S" -o "$out/rv64-$name.o" \
    2>"$out/rv64-$name.asm.log" || { cat "$out/rv64-$name.asm.log" >&2; exit 1; }
  if (rv64_object_is_general_only "$name") 2>/dev/null; then
    echo "the rv64 machine-code scan accepted \`$3\`" >&2; exit 1
  fi
  [ -s "$out/rv64-$name.fp" ] \
    || { echo "the rv64 machine-code scan did not see \`$3\`" >&2; exit 1; }
}
for body in 'fadd.d f1, f2, f3' 'fmv.x.w a0, f1' 'fadd.s fa0, fa1, fa2' \
  'csrr a0, fcsr' 'csrrw a1, frm, a2' 'csrrs zero, fflags, a2'; do
  rv64_scan_fixture rv64stranger rv64gc "$body" <<ASM
.text
.globl ordinary
.type ordinary, @function
ordinary: $body
 ret
ASM
done
rv64_scan_fixture rv64vlen rv64gcv 'vsetvli a0, a1, e8, m1, ta, ma' <<'ASM'
.text
.globl ordinary
.type ordinary, @function
ordinary: vsetvli a0, a1, e8, m1, ta, ma
 ret
ASM
# The vector half of the same scan: an arithmetic and a load instruction
# whose only evidence is a v0..v31 operand, the per-thread vector length
# and type CSRs, and the vector bookkeeping and status CSRs, whose access
# names no vector data register at all. Each is a branch of the scan the
# f-register fixtures cannot reach.
for body in 'vadd.vv v1, v2, v3' 'vle8.v v0, (a0)'; do
  rv64_scan_fixture rv64vector rv64gcv "$body" <<ASM
.text
.globl ordinary
.type ordinary, @function
ordinary: $body
 ret
ASM
done
for body in 'csrr a0, vl' 'csrr a0, vtype' 'csrr a0, vcsr' 'csrr a0, vstart' \
  'csrrw a1, vxrm, a2' 'csrrs zero, vxsat, a3'; do
  rv64_scan_fixture rv64vcsr rv64gcv "$body" <<ASM
.text
.globl ordinary
.type ordinary, @function
ordinary: $body
 ret
ASM
done
# The compressed floating-point forms print as `c.f*` mnemonics, the one
# family of the scan that is neither an operand spelling nor an uncompressed
# mnemonic.
for body in 'c.fld fa0, 8(a0)' 'c.fsd fa2, 8(a0)'; do
  rv64_scan_fixture rv64compressed rv64gc "$body" <<ASM
.text
.globl ordinary
.type ordinary, @function
ordinary: $body
 ret
ASM
done
printf 'not an ELF object\n' >"$out/rv64-corrupt.o"
if (rv64_object_is_general_only corrupt) 2>/dev/null; then
  echo "the rv64 machine-code scan accepted a malformed object" >&2
  exit 1
fi
[ -s "$out/rv64-corrupt.objdump.log" ] \
  || { echo "the rv64 machine-code scan did not report the malformed object" >&2; exit 1; }
if (rv64_object_has_landing_pads corrupt) 2>/dev/null; then
  echo "the rv64 landing-pad scan accepted a malformed object" >&2
  exit 1
fi
[ -s "$out/rv64-corrupt.nm.log" ] \
  || { echo "the rv64 landing-pad scan did not report the malformed object" >&2; exit 1; }
cat >"$out/unwind.S" <<'ASM'
.text
.globl ordinary
.type ordinary, @function
ordinary:
 add a0, a1, a2
 ret
.section .eh_frame,"a",@progbits
.quad 0
ASM
"$asm_clang" --target=riscv64-unknown-elf -c "$out/unwind.S" -o "$out/rv64-unwind.o" \
  2>"$out/rv64-unwind.asm.log" || { cat "$out/rv64-unwind.asm.log" >&2; exit 1; }
if (rv64_object_is_general_only unwind) 2>/dev/null; then
  echo "the rv64 object scan accepted unwind tables" >&2
  exit 1
fi
[ ! -s "$out/rv64-unwind.fp" ] \
  || { echo "the rv64 unwind-table fixture was refused by its instructions" >&2; exit 1; }
cat >"$out/exception.S" <<'ASM'
.text
.globl ordinary
.type ordinary, @function
ordinary:
 add a0, a1, a2
 ret
.section .gcc_except_table,"a",@progbits
.quad 0
ASM
"$asm_clang" --target=riscv64-unknown-elf -c "$out/exception.S" -o "$out/rv64-exception.o" \
  2>"$out/rv64-exception.asm.log" || { cat "$out/rv64-exception.asm.log" >&2; exit 1; }
if (rv64_object_is_general_only exception) 2>/dev/null; then
  echo "the rv64 object scan accepted an exception table" >&2
  exit 1
fi
[ ! -s "$out/rv64-exception.fp" ] \
  || { echo "the rv64 exception-table fixture was refused by its instructions" >&2; exit 1; }
rv64_object Rv64VectorZero "$here/KernelProfileFixture/VectorZero.swift"
rv64_object KCore "$root"/Sources/KCore/*.swift
echo "kernel profile holds"
