#!/bin/sh
# Tarwin section 8.1: hold TarwinIPC, TarwinIPCChannels and
# TarwinIPCObservers, compiled as the kernel compiles them (Embedded Swift
# for each of the three ISAs, against the modules they import), to the
# kernel profile: TARWIN-K0001 context discipline, TARWIN-K0003 unsafe
# invariants, the floating-point rule and the recursion bound.
# `kcore/tests/check-kernel-profile.sh` proves the tool's refusals. Each
# module's aarch64 object is also disassembled: no instruction may name a
# floating-point or vector register, and no target's object may carry
# unwind tables. TarwinIPCRoundTrip is user code and not kernel profiled;
# the kernel-composition module TarwinIPCKernel is held to the same profile
# by `kernel/check-embedded.sh`, which runs tarwin-kernel-check over its
# strict-memory-safety SIL beside the embedded compilation of the modules it
# joins.
set -eu

here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
root=$(CDPATH= cd -- "$here/.." && pwd)
tarwin=$(CDPATH= cd -- "$root/.." && pwd)
kcore=$(CDPATH= cd -- "$tarwin/kcore" && pwd)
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

module() { # name, source directory; compiled against $target.modules
  name=$1 directory=$2
  nice -n 10 swiftc -wmo -parse-as-library -target "$target" \
    -enable-experimental-feature Embedded -enable-experimental-feature Extern \
    -enable-experimental-feature RawLayout -enable-builtin-module \
    -module-name "$name" -I "$out/$target.modules" \
    -emit-module -emit-module-path "$out/$target.modules/$name.swiftmodule" \
    "$directory"/*.swift -o "$out/$target.modules/$name.o" \
    2>"$out/$target.$name.log" || { cat "$out/$target.$name.log" >&2; exit 1; }
}

checked() { # name, source directory: SIL for the profile check
  name=$1 directory=$2
  nice -n 10 swiftc -wmo -parse-as-library -target "$target" \
    -enable-experimental-feature Embedded -enable-experimental-feature Extern \
    -enable-experimental-feature RawLayout -enable-builtin-module \
    -module-name "$name" -I "$out/$target.modules" -strict-memory-safety \
    -emit-silgen -Xllvm -sil-print-debuginfo -o "$out/$target.$name.sil" \
    "$directory"/*.swift 2>"$out/$target.$name.log" || { cat "$out/$target.$name.log" >&2; exit 1; }
  # Strict memory safety makes the compiler demand `unsafe` on every unsafe
  # construct, so a warning here is an unmarked one TARWIN-K0003 could not see.
  if grep -F 'StrictMemorySafety' "$out/$target.$name.log" >/dev/null; then
    cat "$out/$target.$name.log" >&2
    echo "$name ($target) has unsafe constructs not marked \`unsafe\`" >&2
    exit 1
  fi
}

object() { # name, source directory: machine code the way a kernel object is
  name=$1 directory=$2
  case $target in
    aarch64-*) set_regs="-Xcc -mgeneral-regs-only" ;;
    *) set_regs= ;;
  esac
  # shellcheck disable=SC2086
  nice -n 10 swiftc -wmo -parse-as-library -target "$target" \
    -enable-experimental-feature Embedded -enable-experimental-feature Extern \
    -enable-experimental-feature RawLayout -enable-builtin-module \
    -module-name "$name" -I "$out/$target.modules" \
    -Osize -no-allocations $set_regs -Xfrontend -disable-stack-protector \
    -c "$directory"/*.swift -o "$out/$target.$name.o" \
    2>"$out/$target.$name.object.log" || { cat "$out/$target.$name.object.log" >&2; exit 1; }
  if llvm-objdump -h "$out/$target.$name.o" | grep -E '\.eh_frame|\.gcc_except_table' >/dev/null; then
    echo "$name ($target) was built with unwind tables" >&2
    exit 1
  fi
  case $target in
    aarch64-*)
      llvm-objdump -d --no-show-raw-insn "$out/$target.$name.o" \
        | awk -F'\t' 'NF >= 3 { print $2 "\t" $3 }' | sed 's/<[^>]*>//g' \
        | grep -E '(^|[[:space:],[{(])[vqdshbz][0-9]+([] ,.})]|$)' >"$out/$target.$name.fp" || true
      if [ -s "$out/$target.$name.fp" ]; then
        head -n 20 "$out/$target.$name.fp" >&2
        echo "$name ($target) uses floating-point or vector registers" >&2
        exit 1
      fi ;;
  esac
}

sources_of() { # directory: appends --source arguments to the checker command
  for file in "$1"/*.swift; do set -- "$@" --source "$file"; done
}

for target in aarch64-none-none-elf x86_64-unknown-none-elf riscv64-none-none-eabi; do
  mkdir "$out/$target.modules"
  # The dependency chain of check-embedded.sh, module interfaces only.
  module TarwinABI "$tarwin/tarwin-syscall/Sources/TarwinABI"
  module TarwinSyscall "$tarwin/tarwin-syscall/Sources/TarwinSyscall"
  module KCore "$kcore/Sources/KCore"
  module TarwinTime "$tarwin/tarwin-time/Sources/TarwinTime"
  module TarwinObject "$tarwin/tarwin-object/Sources/TarwinObject"
  module TarwinSync "$tarwin/tarwin-sync/Sources/TarwinSync"
  module TarwinSched "$tarwin/tarwin-sched/Sources/TarwinSched"

  checked TarwinIPC "$root/Sources/TarwinIPC"
  set --
  sources_of "$root/Sources/TarwinIPC"
  "$tool" --module TarwinIPC --sil "$out/$target.TarwinIPC.sil" "$@"
  object TarwinIPC "$root/Sources/TarwinIPC"

  module TarwinIPC "$root/Sources/TarwinIPC"
  checked TarwinIPCChannels "$root/Sources/TarwinIPCChannels"
  set --
  sources_of "$root/Sources/TarwinIPCChannels"
  "$tool" --module TarwinIPC --sil "$out/$target.TarwinIPC.sil" \
    --module TarwinIPCChannels --sil "$out/$target.TarwinIPCChannels.sil" "$@"
  object TarwinIPCChannels "$root/Sources/TarwinIPCChannels"

  module TarwinIPCChannels "$root/Sources/TarwinIPCChannels"
  checked TarwinIPCObservers "$root/Sources/TarwinIPCObservers"
  set --
  sources_of "$root/Sources/TarwinIPCObservers"
  "$tool" --module TarwinIPC --sil "$out/$target.TarwinIPC.sil" \
    --module TarwinIPCChannels --sil "$out/$target.TarwinIPCChannels.sil" \
    --module TarwinIPCObservers --sil "$out/$target.TarwinIPCObservers.sil" "$@"
  object TarwinIPCObservers "$root/Sources/TarwinIPCObservers"
done
echo "TarwinIPC, TarwinIPCChannels and TarwinIPCObservers kernel profile holds"
