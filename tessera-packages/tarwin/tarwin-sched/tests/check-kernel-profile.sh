#!/bin/sh
# Tarwin section 8.1: hold TarwinSched, compiled as the kernel compiles it
# (Embedded Swift for each of the three ISAs, together with the TarwinTime
# functions it calls), to the kernel profile: TARWIN-K0001
# context discipline, TARWIN-K0003 unsafe invariants, the floating-point rule
# and the recursion bound. `kcore/tests/check-kernel-profile.sh` proves the
# tool's refusals. The aarch64 object is also disassembled: no instruction
# may name a floating-point or vector register, and no target's object may
# carry unwind tables.
set -eu

here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
root=$(CDPATH= cd -- "$here/.." && pwd)
. "$root/swiftq.sh"
kcore=$(CDPATH= cd -- "$root/../kcore" && pwd)
time=$(CDPATH= cd -- "$root/../tarwin-time" && pwd)
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT HUP INT TERM

if [ -n "${TARWIN_KERNEL_CHECK_TOOL:-}" ]; then
  tool=$TARWIN_KERNEL_CHECK_TOOL
else
  scratch=${TARWIN_KERNEL_CHECK_SCRATCH:-$out/build}
  tarwin_sched_compile swift build -j 2 --package-path "$kcore" --scratch-path "$scratch" \
    --product tarwin-kernel-check >"$out/build.log" 2>&1 || { cat "$out/build.log"; exit 1; }
  tool=$(tarwin_sched_compile swift build --package-path "$kcore" --scratch-path "$scratch" --show-bin-path)/tarwin-kernel-check
fi

embedded() { # target, module, source directory, further swiftc arguments...
  target=$1; module=$2; sources=$3; shift 3
  tarwin_sched_compile swiftc -wmo -parse-as-library -target "$target" \
    -enable-experimental-feature Embedded -enable-experimental-feature Extern \
    -enable-experimental-feature RawLayout -enable-builtin-module \
    -module-name "$module" -I "$out/$target" "$@" "$sources"/*.swift
}

set --
for file in "$root"/Sources/TarwinSched/*.swift; do set -- "$@" --source "$file"; done

for target in aarch64-none-none-elf x86_64-unknown-none-elf riscv64-none-none-eabi; do
  mkdir "$out/$target"
  # TarwinTime: its interface for the import, and its SIL so the calls into
  # it are checked against the contexts it declares.
  embedded "$target" TarwinTime "$time/Sources/TarwinTime" \
    -emit-module -emit-module-path "$out/$target/TarwinTime.swiftmodule" \
    2>"$out/$target.time.log" || { cat "$out/$target.time.log" >&2; exit 1; }
  embedded "$target" TarwinTime "$time/Sources/TarwinTime" \
    -emit-silgen -Xllvm -sil-print-debuginfo -o "$out/$target.time.sil" \
    2>"$out/$target.time.log" || { cat "$out/$target.time.log" >&2; exit 1; }
  embedded "$target" TarwinSched "$root/Sources/TarwinSched" -strict-memory-safety \
    -emit-silgen -Xllvm -sil-print-debuginfo \
    -o "$out/$target.sil" 2>"$out/$target.log" || { cat "$out/$target.log" >&2; exit 1; }
  # Strict memory safety makes the compiler demand `unsafe` on every unsafe
  # construct, so a warning here is an unmarked one TARWIN-K0003 could not see.
  if grep -F 'StrictMemorySafety' "$out/$target.log" >/dev/null; then
    cat "$out/$target.log" >&2
    echo "TarwinSched ($target) has unsafe constructs not marked \`unsafe\`" >&2
    exit 1
  fi
  "$tool" --module TarwinTime --sil "$out/$target.time.sil" \
    --module TarwinSched --sil "$out/$target.sil" "$@"

  # Rules 2 and 4 on the machine code, compiled the way a kernel object is.
  case $target in
    aarch64-*) set_regs="-Xcc -mgeneral-regs-only" ;;
    *) set_regs= ;;
  esac
  # shellcheck disable=SC2086
  embedded "$target" TarwinSched "$root/Sources/TarwinSched" -Osize -no-allocations $set_regs -Xfrontend -disable-stack-protector \
    -c -o "$out/$target.o" 2>"$out/$target.object.log" \
    || { cat "$out/$target.object.log" >&2; exit 1; }
  if tarwin_sched_compile llvm-objdump -h "$out/$target.o" | grep -E '\.eh_frame|\.gcc_except_table' >/dev/null; then
    echo "TarwinSched ($target) was built with unwind tables" >&2
    exit 1
  fi
  case $target in
    aarch64-*)
      tarwin_sched_compile llvm-objdump -d --no-show-raw-insn "$out/$target.o" \
        | awk -F'\t' 'NF >= 3 { print $2 "\t" $3 }' | sed 's/<[^>]*>//g' \
        | grep -E '(^|[[:space:],[{(])[vqdshbz][0-9]+([] ,.})]|$)' >"$out/$target.fp" || true
      if [ -s "$out/$target.fp" ]; then
        head -n 20 "$out/$target.fp" >&2
        echo "TarwinSched ($target) uses floating-point or vector registers" >&2
        exit 1
      fi ;;
  esac
done
echo "TarwinSched kernel profile holds"
