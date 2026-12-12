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
  llvm-objdump -d --no-show-raw-insn "$out/$module.o" \
    | awk -F'\t' 'NF >= 3 { print $2 "\t" $3 }' | sed 's/<[^>]*>//g' \
    | grep -E '(^|[[:space:],[{(])[vqdshbz][0-9]+([] ,.})]|$)' >"$out/$module.fp" || true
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
      if (instruction != "bti c" && instruction != "bti jc" && instruction != "paciasp")
        print name " " instruction
    }' "$out/$module.global" - >"$out/$module.pads"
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
if (object_has_landing_pads VectorZero) 2>/dev/null; then
  echo "missing landing pads in an unprotected object were not found" >&2
  exit 1
fi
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
  # AMX tiles. The x87, MXCSR, XSAVE and tile-configuration instructions
  # touch the same thread state without naming a register — `fninit` has no
  # operands at all — so the mnemonic is read beside the operand list, the
  # same rule `check-image-general-registers.sh` applies to a linked kernel.
  # (XCR0 and the XSS register are not that state: they hold no data of a
  # thread.) A store below the stack pointer is the red zone.
  llvm-objdump -d --no-show-raw-insn "$out/x64-$module.o" | awk -F'\t' '
    /^[ \t]*[0-9a-f]+:/ {
      mnemonic = $2; gsub(/[ \t]+/, "", mnemonic)
      operands = $3; gsub(/<[^>]*>/, "", operands)
      if (operands ~ /%([xyz]mm[0-9]+|mm[0-7]|tmm[0-7]|st(\([0-7]\))?|k[0-7])([ ,)}]|$)/ \
          || operands ~ /[ ,]-0x[0-9a-f]+\(%rsp\)/ \
          || mnemonic ~ /^(f[a-z0-9]+|xsave[a-z0-9]*|xrstor[a-z0-9]*|v?ldmxcsr|v?stmxcsr|emms|ldtilecfg|sttilecfg|tilerelease)$/)
        print $2 "\t" operands
    }' >"$out/x64-$module.fp"
  if [ -s "$out/x64-$module.fp" ]; then
    head -n 20 "$out/x64-$module.fp" >&2
    echo "$module uses floating-point or vector registers, or a red zone, for x86-64" >&2
    exit 1
  fi
  if llvm-objdump -h "$out/x64-$module.o" | grep -E '\.eh_frame|\.gcc_except_table' >/dev/null; then
    echo "$module was built with unwind tables for x86-64" >&2
    exit 1
  fi
}
# Section 25.2 (forward-edge integrity) on x86-64: with CET indirect-branch
# tracking on in supervisor mode, a function reached by an indirect call or
# jump faults unless its first instruction is `endbr64`.
x64_object_has_landing_pads() { # module
  module=$1
  llvm-nm --defined-only --extern-only "$out/x64-$module.o" \
    | awk '$2 == "T" || $2 == "W" { print $3 }' >"$out/x64-$module.global"
  llvm-objdump -d --no-show-raw-insn "$out/x64-$module.o" | awk -F'\t' '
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
    }' "$out/x64-$module.global" - >"$out/x64-$module.pads"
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
nice -n 10 swiftc -wmo -parse-as-library -target x86_64-unknown-none-elf \
  -enable-experimental-feature Embedded -O -module-name X64VectorZero \
  "$here/KernelProfileFixture/VectorZero.swift" -c -o "$out/x64-X64VectorZero.o" 2>>"$out/x64-unrestricted.log" \
  || { cat "$out/x64-unrestricted.log" >&2; exit 1; }
if (x64_object_has_landing_pads X64VectorZero) 2>/dev/null; then
  echo "missing landing pads in an unprotected x86-64 object were not found" >&2
  exit 1
fi
# The scan fixtures are assembled, not compiled: no compile of kernel Swift
# emits them, so the proof that the scan sees them needs hand-written machine
# code. The harness names the Embedded toolchain's clang; outside it the
# compiler's own companion is the clang beside the objects the rest of this
# script inspects.
asm_clang=${TARWIN_EMBEDDED_TOOLCHAIN_CLANG:-clang}

# The scan also sees what the restrictions prevent in machine code of the
# families a register scan alone cannot reach: an x87 operation names no
# operand register at all (`fninit`), the MXCSR and XSAVE families and the
# tile-configuration instructions name memory or nothing, and a red-zone
# store names only the stack pointer. Each assembled fixture must be
# refused, and the refusal must be the instruction scan — the fixtures carry
# no unwind tables, so an empty scan file would mean the refusal came from
# the wrong half of the rule.
x64_scan_fixture() { # name, assembly on standard input
  name=$1
  cat >"$out/$name.S"
  "$asm_clang" --target=x86_64-unknown-elf -c "$out/$name.S" -o "$out/x64-$name.o" 2>"$out/x64-$name.asm.log" \
    || { cat "$out/x64-$name.asm.log" >&2; exit 1; }
  if (x64_object_is_general_only "$name") 2>/dev/null; then
    echo "the x86-64 machine-code scan accepted \`$2\`" >&2; exit 1
  fi
  [ -s "$out/x64-$name.fp" ] \
    || { echo "the x86-64 machine-code scan did not see \`$2\`" >&2; exit 1; }
}
for body in 'fninit' 'fld %st(1)' 'ldmxcsr (%rdi)' 'stmxcsr (%rdi)' \
  'xsave64 (%rdi)' 'xrstor64 (%rsi)' 'emms' 'movq %mm3, %rax' \
  'kmovq %k1, %rax' 'movq %rax, -8(%rsp)' 'vmovdqa %ymm1, (%rdi)' \
  'vpxord %zmm2, %zmm2, %zmm2'; do
  x64_scan_fixture x64stranger "$body" <<ASM
.text
.globl ordinary
.type ordinary, @function
ordinary: $body
 ret
ASM
done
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
  # (v0..v31, never a hexadecimal token), the vector-length mnemonics and
  # the thread-state CSRs are still read in the operands. (sstatus.FS and
  # sstatus.VS are not thread data: they hold no data of a thread.)
  llvm-objdump -d --no-show-raw-insn "$out/rv64-$module.o" | awk -F'\t' '
    /^[ \t]*[0-9a-f]+:/ {
      mnemonic = $2; gsub(/[ \t]+/, "", mnemonic)
      operands = $3; gsub(/<[^>]*>/, "", operands)
      if ((mnemonic ~ /^f/ && mnemonic !~ /^fence/) \
          || mnemonic ~ /^c\.f/ \
          || mnemonic ~ /^vset[a-z]*$/ \
          || operands ~ /(^|[ ,(])v[0-9]+([ ,).]|$)/ \
          || operands ~ /(^|[ ,])(fcsr|frm|fflags|vstart|vxsat|vxrm|vcsr)([ ,]|$)/)
        print $2 "\t" operands
    }' >"$out/rv64-$module.fp"
  if [ -s "$out/rv64-$module.fp" ]; then
    head -n 20 "$out/rv64-$module.fp" >&2
    echo "$module uses floating-point or vector registers for rv64" >&2
    exit 1
  fi
  if llvm-objdump -h "$out/rv64-$module.o" | grep -E '\.eh_frame|\.gcc_except_table' >/dev/null; then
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
  llvm-nm --defined-only --extern-only "$out/rv64-$module.o" \
    | awk '$2 == "T" || $2 == "W" { print $3 }' >"$out/rv64-$module.global"
  llvm-objdump -d --no-show-raw-insn "$out/rv64-$module.o" | awk -F'\t' '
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
    }' "$out/rv64-$module.global" - >"$out/rv64-$module.pads"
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
rv64_object Rv64VectorZero "$here/KernelProfileFixture/VectorZero.swift"
rv64_object KCore "$root"/Sources/KCore/*.swift
echo "kernel profile holds"
