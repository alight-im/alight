#!/bin/sh
# Tarwin section 8.1: hold TarwinSync and TarwinSyncObjects, compiled as the
# kernel compiles them (Embedded Swift for each of the three ISAs), to the
# kernel profile:
# TARWIN-K0001 context discipline, TARWIN-K0003 unsafe invariants, the
# floating-point rule and the recursion bound (decisions SY-019, SY-020).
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

if [ -n "${TARWIN_KERNEL_CHECK_TOOL:-}" ]; then
  tool=$TARWIN_KERNEL_CHECK_TOOL
else
  scratch=${TARWIN_KERNEL_CHECK_SCRATCH:-$out/build}
  nice -n 10 swift build -j 2 --package-path "$kcore" --scratch-path "$scratch" \
    --product tarwin-kernel-check >"$out/build.log" 2>&1 || { cat "$out/build.log"; exit 1; }
  tool=$(swift build --package-path "$kcore" --scratch-path "$scratch" --show-bin-path)/tarwin-kernel-check
fi

embedded() { # target, further swiftc arguments...
  target=$1; shift
  nice -n 10 swiftc -wmo -parse-as-library -target "$target" \
    -enable-experimental-feature Embedded -enable-experimental-feature Extern \
    -enable-experimental-feature RawLayout -enable-builtin-module \
    -module-name TarwinSync "$@" "$root"/Sources/TarwinSync/*.swift
}

module() { # name, directory, further swiftc arguments: compiled against $target.modules
  name=$1 directory=$2; shift 2
  [ $# -gt 0 ] || set -- -emit-module -emit-module-path "$out/$target.modules/$name.swiftmodule"
  nice -n 10 swiftc -wmo -parse-as-library -target "$target" \
    -enable-experimental-feature Embedded -enable-experimental-feature Extern \
    -enable-experimental-feature RawLayout -enable-builtin-module \
    -module-name "$name" -I "$out/$target.modules" "$@" "$directory"/*.swift \
    2>"$out/$target.$name.log" || { cat "$out/$target.$name.log" >&2; exit 1; }
}

set --
for file in "$root"/Sources/TarwinSync/*.swift; do set -- "$@" --source "$file"; done

for target in aarch64-none-none-elf x86_64-unknown-none-elf riscv64-none-none-eabi; do
  embedded "$target" -strict-memory-safety -emit-silgen -Xllvm -sil-print-debuginfo \
    -o "$out/$target.sil" 2>"$out/$target.log" || { cat "$out/$target.log" >&2; exit 1; }
  # Strict memory safety makes the compiler demand `unsafe` on every unsafe
  # construct, so a warning here is an unmarked one TARWIN-K0003 could not see.
  if grep -F 'StrictMemorySafety' "$out/$target.log" >/dev/null; then
    cat "$out/$target.log" >&2
    echo "TarwinSync ($target) has unsafe constructs not marked \`unsafe\`" >&2
    exit 1
  fi
  "$tool" --module TarwinSync --sil "$out/$target.sil" "$@"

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
    echo "TarwinSync ($target) was built with unwind tables" >&2
    exit 1
  fi
  case $target in
    aarch64-*)
      llvm-objdump -d --no-show-raw-insn "$out/$target.o" \
        | awk -F'\t' 'NF >= 3 { print $2 "\t" $3 }' | sed 's/<[^>]*>//g' \
        | grep -E '(^|[[:space:],[{(])[vqdshbz][0-9]+([] ,.})]|$)' >"$out/$target.fp" || true
      if [ -s "$out/$target.fp" ]; then
        head -n 20 "$out/$target.fp" >&2
        echo "TarwinSync ($target) uses floating-point or vector registers" >&2
        exit 1
      fi ;;
  esac

  # TarwinSyncObjects joins the two layers, so it is checked against the
  # modules of both.
  mkdir "$out/$target.modules"
  module TarwinObject "$root/../tarwin-object/Sources/TarwinObject"
  module TarwinSync "$root/Sources/TarwinSync"
  module TarwinSyncObjects "$root/Sources/TarwinSyncObjects" -strict-memory-safety \
    -emit-silgen -Xllvm -sil-print-debuginfo -o "$out/$target.objects.sil"
  if grep -F 'StrictMemorySafety' "$out/$target.TarwinSyncObjects.log" >/dev/null; then
    cat "$out/$target.TarwinSyncObjects.log" >&2
    echo "TarwinSyncObjects ($target) has unsafe constructs not marked \`unsafe\`" >&2
    exit 1
  fi
  set --
  for file in "$root"/Sources/TarwinSyncObjects/*.swift; do set -- "$@" --source "$file"; done
  "$tool" --module TarwinSyncObjects --sil "$out/$target.objects.sil" "$@"
  set --
  for file in "$root"/Sources/TarwinSync/*.swift; do set -- "$@" --source "$file"; done
done
echo "TarwinSync and TarwinSyncObjects kernel profile holds"
