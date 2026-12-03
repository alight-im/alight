#!/bin/sh
# Tarwin section 8.1: hold TarwinPanicFaults, compiled as the kernel compiles
# it, to the kernel profile on each target: TARWIN-K0001 context discipline
# against what TarwinPanic, KCore and the target's architecture port declare,
# TARWIN-K0003 unsafe invariants and the recursion bound. It runs inside a
# kernel fault, so everything it calls must be callable in any context.
# `check-embedded.sh` holds the object rules.
set -eu

here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
root=$(CDPATH= cd -- "$here/.." && pwd)
tarwin=$(CDPATH= cd -- "$root/.." && pwd)
kcore=$tarwin/kcore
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
    -enable-experimental-feature RawLayout -enable-experimental-feature Volatile \
    -enable-builtin-module \
    -module-name "$module" -I "$out/$target" "$@" "$sources"/*.swift
}

both() { # target, module, source directory: the interface and the SIL
  embedded "$1" "$2" "$3" -emit-module -emit-module-path "$out/$1/$2.swiftmodule" \
    2>"$out/$1.$2.log" || { cat "$out/$1.$2.log" >&2; exit 1; }
  embedded "$1" "$2" "$3" -strict-memory-safety -emit-silgen -Xllvm -sil-print-debuginfo \
    -o "$out/$1.$2.sil" 2>"$out/$1.$2.log" || { cat "$out/$1.$2.log" >&2; exit 1; }
}

for pair in aarch64-none-none-elf:aarch64:Aarch64 x86_64-unknown-none-elf:x64:X64 \
  riscv64-none-none-eabi:rv64:Rv64; do
  target=${pair%%:*}; rest=${pair#*:}; port=${rest%%:*}; arch=TarwinArch${rest#*:}
  mkdir "$out/$target"
  both "$target" KCore "$kcore/Sources/KCore"
  both "$target" "$arch" "$tarwin/tarwin-arch-$port/Sources/$arch"
  both "$target" TarwinPanic "$root/Sources/TarwinPanic"
  both "$target" TarwinPanicFaults "$here/Sources/TarwinPanicFaults"
  if grep -F 'StrictMemorySafety' "$out/$target.TarwinPanicFaults.log" >/dev/null; then
    cat "$out/$target.TarwinPanicFaults.log" >&2
    echo "TarwinPanicFaults ($target) has unsafe constructs not marked \`unsafe\`" >&2
    exit 1
  fi
  # One program: the module's own sources are the ones checked; its calls
  # into the other three are checked against the contexts those declare.
  for file in "$here"/Sources/TarwinPanicFaults/*.swift; do printf -- '--source\n%s\n' "$file"; done \
    | tr '\n' '\0' | xargs -0 "$tool" \
      --module KCore --sil "$out/$target.KCore.sil" \
      --module "$arch" --sil "$out/$target.$arch.sil" \
      --module TarwinPanic --sil "$out/$target.TarwinPanic.sil" \
      --module TarwinPanicFaults --sil "$out/$target.TarwinPanicFaults.sil"
done
echo "TarwinPanicFaults kernel profile holds"
