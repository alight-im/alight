#!/bin/sh
# Tarwin section 8.1: hold TarwinPanic and TarwinPanicEntry, compiled as the
# kernel compiles them (Embedded Swift for each of the three ISAs, together
# with the KCore functions they call), to the kernel profile: TARWIN-K0001 context
# discipline, TARWIN-K0003 unsafe invariants, the floating-point rule and
# the recursion bound. `kcore/tests/check-kernel-profile.sh` proves the
# tool's refusals. The aarch64 objects are also disassembled: no instruction
# may name a floating-point or vector register, and no target's object may
# carry unwind tables.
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

embedded() { # target, module, source directory, further swiftc arguments...
  target=$1; module=$2; sources=$3; shift 3
  nice -n 10 swiftc -wmo -parse-as-library -target "$target" \
    -enable-experimental-feature Embedded -enable-experimental-feature Extern \
    -enable-experimental-feature RawLayout -enable-builtin-module \
    -module-name "$module" -I "$out/$target" "$@" "$sources"/*.swift
}

sources() { # module: its files as --source arguments, one per line
  for file in "$root/Sources/$1"/*.swift; do printf -- '--source\n%s\n' "$file"; done
}

profile() { # target, module: SIL, unmarked unsafe constructs, object rules
  target=$1; module=$2
  embedded "$target" "$module" "$root/Sources/$module" -strict-memory-safety \
    -emit-silgen -Xllvm -sil-print-debuginfo \
    -o "$out/$target.$module.sil" 2>"$out/$target.$module.log" \
    || { cat "$out/$target.$module.log" >&2; exit 1; }
  # Strict memory safety makes the compiler demand `unsafe` on every unsafe
  # construct, so a warning here is an unmarked one TARWIN-K0003 could not see.
  if grep -F 'StrictMemorySafety' "$out/$target.$module.log" >/dev/null; then
    cat "$out/$target.$module.log" >&2
    echo "$module ($target) has unsafe constructs not marked \`unsafe\`" >&2
    exit 1
  fi

  # Rules 2 and 4 on the machine code, compiled the way a kernel object is.
  case $target in
    aarch64-*) set_regs="-Xcc -mgeneral-regs-only" ;;
    *) set_regs= ;;
  esac
  # shellcheck disable=SC2086
  embedded "$target" "$module" "$root/Sources/$module" -Osize -no-allocations $set_regs \
    -emit-module -emit-module-path "$out/$target/$module.swiftmodule" \
    -c -o "$out/$target.$module.o" 2>"$out/$target.$module.object.log" \
    || { cat "$out/$target.$module.object.log" >&2; exit 1; }
  if llvm-objdump -h "$out/$target.$module.o" | grep -E '\.eh_frame|\.gcc_except_table' >/dev/null
  then
    echo "$module ($target) was built with unwind tables" >&2
    exit 1
  fi
  case $target in
    aarch64-*)
      llvm-objdump -d --no-show-raw-insn "$out/$target.$module.o" \
        | awk -F'\t' 'NF >= 3 { print $2 "\t" $3 }' | sed 's/<[^>]*>//g' \
        | grep -E '(^|[[:space:],[{(])[vqdshbz][0-9]+([] ,.})]|$)' >"$out/$target.fp" || true
      if [ -s "$out/$target.fp" ]; then
        head -n 20 "$out/$target.fp" >&2
        echo "$module ($target) uses floating-point or vector registers" >&2
        exit 1
      fi ;;
  esac
}

for target in aarch64-none-none-elf x86_64-unknown-none-elf riscv64-none-none-eabi; do
  mkdir "$out/$target"
  # KCore: its interface for the import, and its SIL so the calls into it
  # are checked against the contexts it declares.
  embedded "$target" KCore "$kcore/Sources/KCore" \
    -emit-module -emit-module-path "$out/$target/KCore.swiftmodule" \
    2>"$out/$target.kcore.log" || { cat "$out/$target.kcore.log" >&2; exit 1; }
  embedded "$target" KCore "$kcore/Sources/KCore" \
    -emit-silgen -Xllvm -sil-print-debuginfo -o "$out/$target.kcore.sil" \
    2>"$out/$target.kcore.log" || { cat "$out/$target.kcore.log" >&2; exit 1; }
  profile "$target" TarwinPanic
  profile "$target" TarwinPanicEntry
  profile "$target" TarwinWatchdogEntry
  profile "$target" TarwinCriticalEntry
  # One program: the entries' calls into TarwinPanic and KCore are checked
  # against the contexts those declare.
  { sources TarwinPanic; sources TarwinPanicEntry; sources TarwinWatchdogEntry; sources TarwinCriticalEntry; } | tr '\n' '\0' | xargs -0 "$tool" \
    --module KCore --sil "$out/$target.kcore.sil" \
    --module TarwinPanic --sil "$out/$target.TarwinPanic.sil" \
    --module TarwinPanicEntry --sil "$out/$target.TarwinPanicEntry.sil" \
    --module TarwinWatchdogEntry --sil "$out/$target.TarwinWatchdogEntry.sil" \
    --module TarwinCriticalEntry --sil "$out/$target.TarwinCriticalEntry.sil"
done
echo "TarwinPanic kernel profile holds"
