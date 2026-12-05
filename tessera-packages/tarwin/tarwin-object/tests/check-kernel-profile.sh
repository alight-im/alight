#!/bin/sh
# Tarwin section 8.1: hold TarwinObject, compiled as the kernel compiles it
# (Embedded Swift for each of the three ISAs), to the kernel profile:
# TARWIN-K0001 context discipline, TARWIN-K0003 unsafe invariants, the
# floating-point rule and the recursion bound (decision OC-003).
# `kcore/tests/check-kernel-profile.sh` proves the tool's refusals. The
# aarch64 object is also disassembled: no instruction may name a
# floating-point or vector register, and no target's object may carry
# unwind tables.
set -eu

here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
root=$(CDPATH= cd -- "$here/.." && pwd)
kcore=$(CDPATH= cd -- "$root/../kcore" && pwd)
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT HUP INT TERM
compiler=${SWIFTC:-swiftc}
queue=${TARWIN_SWIFTQ:-$(command -v swiftq 2>/dev/null || true)}
if [ -z "$queue" ] && [ "${TARWIN_SCRIPT_QUEUE:-}" != yes ] && [ -z "${SWIFTQ_HELD:-}" ]; then
  echo "swiftq is required for TarwinObject kernel-profile compilation" >&2
  exit 2
fi

# Every compiler/SwiftPM admission goes through the machine-wide queue. When
# the whole gate itself already holds a queue slot, nested admissions must use
# the compiler directly rather than deadlocking behind their own client.
run_swift() {
  if [ "${TARWIN_SCRIPT_QUEUE:-}" = yes ] || [ -n "${SWIFTQ_HELD:-}" ]; then
    nice -n 10 swift "$@"
  else
    "$queue" run nice -n 10 swift "$@"
  fi
}

run_swiftc() {
  if [ "${TARWIN_SCRIPT_QUEUE:-}" = yes ] || [ -n "${SWIFTQ_HELD:-}" ]; then
    nice -n 10 "$compiler" "$@"
  else
    "$queue" run nice -n 10 "$compiler" "$@"
  fi
}

if [ -n "${TARWIN_KERNEL_CHECK_TOOL:-}" ]; then
  tool=$TARWIN_KERNEL_CHECK_TOOL
else
  scratch=${TARWIN_KERNEL_CHECK_SCRATCH:-$out/build}
  run_swift build -j 2 --package-path "$kcore" --scratch-path "$scratch" \
    --product tarwin-kernel-check >"$out/build.log" 2>&1 || { cat "$out/build.log"; exit 1; }
  tool=$(run_swift build --package-path "$kcore" --scratch-path "$scratch" --show-bin-path)/tarwin-kernel-check
fi

embedded() { # target, further swiftc arguments...
  target=$1; shift
  run_swiftc -wmo -parse-as-library -target "$target" \
    -enable-experimental-feature Embedded -enable-experimental-feature Extern \
    -enable-experimental-feature RawLayout -enable-builtin-module \
    -module-name TarwinObject "$@" "$root"/Sources/TarwinObject/*.swift
}

set --
for file in "$root"/Sources/TarwinObject/*.swift; do set -- "$@" --source "$file"; done

for target in aarch64-none-none-elf x86_64-unknown-none-elf riscv64-none-none-eabi; do
  embedded "$target" -strict-memory-safety -emit-silgen -Xllvm -sil-print-debuginfo \
    -o "$out/$target.sil" 2>"$out/$target.log" || { cat "$out/$target.log" >&2; exit 1; }
  # Strict memory safety makes the compiler demand `unsafe` on every unsafe
  # construct, so a warning here is an unmarked one TARWIN-K0003 could not see.
  if grep -F 'StrictMemorySafety' "$out/$target.log" >/dev/null; then
    cat "$out/$target.log" >&2
    echo "TarwinObject ($target) has unsafe constructs not marked \`unsafe\`" >&2
    exit 1
  fi
  "$tool" --module TarwinObject --sil "$out/$target.sil" "$@"

  # Rules 2 and 4 on the machine code, compiled the way a kernel object is.
  case $target in
    aarch64-*) set_regs="-Xcc -mgeneral-regs-only" ;;
    *) set_regs= ;;
  esac
  # shellcheck disable=SC2086
  embedded "$target" -Osize -no-allocations $set_regs -Xfrontend -disable-stack-protector \
    -c -o "$out/$target.o" 2>"$out/$target.object.log" \
    || { cat "$out/$target.object.log" >&2; exit 1; }
  if llvm-objdump -h "$out/$target.o" | grep -E '\.eh_frame|\.gcc_except_table' >/dev/null; then
    echo "TarwinObject ($target) was built with unwind tables" >&2
    exit 1
  fi
  case $target in
    aarch64-*)
      llvm-objdump -d --no-show-raw-insn "$out/$target.o" \
        | awk -F'\t' 'NF >= 3 { print $2 "\t" $3 }' | sed 's/<[^>]*>//g' \
        | grep -E '(^|[[:space:],[{(])[vqdshbz][0-9]+([] ,.})]|$)' >"$out/$target.fp" || true
      if [ -s "$out/$target.fp" ]; then
        head -n 20 "$out/$target.fp" >&2
        echo "TarwinObject ($target) uses floating-point or vector registers" >&2
        exit 1
      fi ;;
  esac
done
echo "TarwinObject kernel profile holds"
