#!/bin/sh
# Hold the index mask of section 25.8 to what makes it a mitigation, on every
# kernel target: its compiled body is straight-line arithmetic (nothing a
# predictor can steer and no conditional select), and a caller that has just
# made the same comparison still calls it rather than having it folded away.
# Needs `swiftc` with the Embedded standard libraries, `llvm-nm` and
# `llvm-objdump`.
set -eu
root=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT
compiler=${SWIFTC:-swiftc}

# A table read the way the kernel makes one: bounds check, then the masked
# index.
cat >"$out/Caller.swift" <<'CALLER'
@inline(never)
public func checkedRead(_ table: UnsafePointer<UInt8>, _ index: UInt, bound: UInt) -> UInt8 {
  guard index < bound else { return 0 }
  return table[Int(bitPattern: speculationSafeIndex(index, bound: bound))]
}
CALLER

for target in aarch64-none-none-elf x86_64-unknown-none-elf riscv64-none-none-eabi; do
  case "$target" in
    aarch64-*) allowed='and|bic|orr|orn|eor|eon|mvn|neg|sub|add|asr|lsr|mov|ret|bti|paciasp|autiasp|retaa' ;;
    x86_64-*) allowed='andq|andnq|orq|xorq|notq|negq|subq|addq|sarq|shrq|movq|leaq|pushq|popq|retq|endbr64|nop|nopw|nopl|xchgw' ;;
    riscv64-*) allowed='and|andn|or|orn|xor|xnor|not|neg|sub|add|srai|srli|mv|ret|lpad' ;;
  esac
  object="$out/$target.o"
  "$compiler" -target "$target" -wmo -O -no-allocations -parse-as-library \
    -enable-experimental-feature Embedded -module-name TarwinSecurity \
    -c "$root/Sources/TarwinSecurity/SpeculativeIndex.swift" "$out/Caller.swift" -o "$object"

  mask=$(llvm-nm --defined-only "$object" | awk '$3 ~ /speculationIndexMask/ { print $3 }')
  caller=$(llvm-nm --defined-only "$object" | awk '$3 ~ /checkedRead/ { print $3 }')
  [ -n "$mask" ] && [ "$(printf '%s\n' "$mask" | wc -l)" -eq 1 ] && [ -n "$caller" ] || {
    echo "$target: the mask or its caller is not a single emitted function" >&2
    exit 1
  }

  llvm-objdump -d --no-show-raw-insn --no-leading-addr --disassemble-symbols="$mask" "$object" |
    awk 'seen && NF { print $1 } /^<.*>:$/ { seen = 1 }' >"$out/mnemonics"
  [ -s "$out/mnemonics" ] || {
    echo "$target: no instructions disassembled for the mask" >&2
    exit 1
  }
  if grep -Evx "$allowed" "$out/mnemonics" >"$out/refused"; then
    echo "$target: the index mask is not straight-line arithmetic:" >&2
    sort -u "$out/refused" >&2
    exit 1
  fi

  llvm-objdump -dr --no-show-raw-insn --disassemble-symbols="$caller" "$object" |
    grep -F "$mask" >/dev/null || {
    echo "$target: a bounds-checked caller no longer calls the index mask" >&2
    exit 1
  }
  echo "Index mask is branch-free and kept by its caller: $target"
done
