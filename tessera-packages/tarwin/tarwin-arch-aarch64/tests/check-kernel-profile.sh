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

silgen() { # module, extra swiftc arguments..., sources
  module=$1; shift
  nice -n 10 swiftc -wmo -parse-as-library -target aarch64-none-none-elf \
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
echo "aarch64 kernel profile holds"
