#!/bin/sh
# Tarwin section 8.1: hold the system-call layer's kernel modules (TarwinABI,
# TarwinSyscall, TarwinSyscallExact, the three provider modules and the
# kernel-side call context TarwinCallKernel, TarwinUserCopy, the join to each
# architecture's unprivileged copy routines, TarwinChannelCalls, the channel
# write/read providers, TarwinWaitDonation, the join between the wait tables
# and the scheduler's propagation graph, TarwinTimeKernel, the kernel's clocks
# under the time calls, TarwinStreamKernel, the kernel-mediated stream rings,
# TarwinLaunchKernel, the kernel half of Process.launch, TarwinWorkIntervalKernel,
# the kernel's work-interval objects, TarwinDiagnosticsKernel, the kernel
# log and trace rings, and TarwinFaultJoin, the architecture-to-memory and
# control-fault exception join), compiled as the kernel compiles them (Embedded
# Swift for each of the three ISAs), to the kernel profile: TARWIN-K0001
# context discipline, TARWIN-K0003 unsafe invariants, the floating-point
# rule and the recursion bound (decisions EX-131, EX-214, EX-220 and EX-222). Each
# architecture's first-entry frame constructor is held on its own target.
# TarwinIPC and TarwinIPCChannels are compiled only as
# module interfaces; tarwin-ipc's own script holds them to the profile.
# `kcore/tests/check-kernel-profile.sh` proves the tool's refusals. Each
# aarch64 object is also disassembled: no instruction may name a
# floating-point or vector register, and no target's object may carry unwind
# tables. KCore, TarwinObject and TarwinSync are compiled only as the modules
# the providers import; their own scripts hold them to the profile.
# TarwinIoCompletion is compiled only as the module the stream and launch
# modules import; tarwin-device's own scripts hold it to the profile.
set -eu

here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
root=$(CDPATH= cd -- "$here/.." && pwd)
tarwin=$(CDPATH= cd -- "$root/.." && pwd)
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT HUP INT TERM

if [ -n "${TARWIN_KERNEL_CHECK_TOOL:-}" ]; then
  tool=$TARWIN_KERNEL_CHECK_TOOL
else
  scratch=${TARWIN_KERNEL_CHECK_SCRATCH:-$out/build}
  nice -n 10 swift build -j 2 --package-path "$tarwin/kcore" --scratch-path "$scratch" \
    --product tarwin-kernel-check >"$out/build.log" 2>&1 || { cat "$out/build.log"; exit 1; }
  tool=$(swift build --package-path "$tarwin/kcore" --scratch-path "$scratch" --show-bin-path)/tarwin-kernel-check
fi

embedded() { # target, module, directory, further swiftc arguments...
  target=$1 module=$2 directory=$3; shift 3
  nice -n 10 swiftc -wmo -parse-as-library -target "$target" \
    -enable-experimental-feature Embedded -enable-experimental-feature Extern \
    -enable-experimental-feature RawLayout -enable-builtin-module \
    -module-name "$module" -I "$out/$target" "$@" "$directory"/*.swift
}

imported() { # target, module, directory, further swiftc arguments...: a module the checked ones import
  target=$1 module=$2 directory=$3; shift 3
  embedded "$target" "$module" "$directory" "$@" -emit-module -emit-module-path "$out/$target/$module.swiftmodule" \
    2>"$out/$target/$module.module.log" || { cat "$out/$target/$module.module.log" >&2; exit 1; }
}

held() { # target, module, directory: compile, check, then emit the module
  target=$1 module=$2 directory=$3
  stage=$out/$target
  embedded "$target" "$module" "$directory" -strict-memory-safety -emit-silgen \
    -Xllvm -sil-print-debuginfo -o "$stage/$module.sil" 2>"$stage/$module.log" \
    || { cat "$stage/$module.log" >&2; exit 1; }
  # Strict memory safety makes the compiler demand `unsafe` on every unsafe
  # construct, so a warning here is an unmarked one TARWIN-K0003 could not see.
  if grep -F 'StrictMemorySafety' "$stage/$module.log" >/dev/null; then
    cat "$stage/$module.log" >&2
    echo "$module ($target) has unsafe constructs not marked \`unsafe\`" >&2
    exit 1
  fi
  set --
  for file in "$directory"/*.swift; do set -- "$@" --source "$file"; done
  "$tool" --module "$module" --sil "$stage/$module.sil" "$@"

  # Rules 2 and 4 on the machine code, compiled the way a kernel object is.
  case $target in
    aarch64-*) set_regs="-Xcc -mgeneral-regs-only" ;;
    *) set_regs= ;;
  esac
  # shellcheck disable=SC2086
  embedded "$target" "$module" "$directory" -Osize -no-allocations $set_regs \
    -Xfrontend -disable-stack-protector \
    -emit-module -emit-module-path "$stage/$module.swiftmodule" \
    -emit-object -o "$stage/$module.o" 2>"$stage/$module.object.log" \
    || { cat "$stage/$module.object.log" >&2; exit 1; }
  if llvm-objdump -h "$stage/$module.o" | grep -E '\.eh_frame|\.gcc_except_table' >/dev/null; then
    echo "$module ($target) was built with unwind tables" >&2
    exit 1
  fi
  case $target in
    aarch64-*)
      llvm-objdump -d --no-show-raw-insn "$stage/$module.o" \
        | awk -F'\t' 'NF >= 3 { print $2 "\t" $3 }' | sed 's/<[^>]*>//g' \
        | grep -E '(^|[[:space:],[{(])[vqdshbz][0-9]+([] ,.})]|$)' >"$stage/$module.fp" || true
      if [ -s "$stage/$module.fp" ]; then
        head -n 20 "$stage/$module.fp" >&2
        echo "$module ($target) uses floating-point or vector registers" >&2
        exit 1
      fi ;;
  esac
}

for target in aarch64-none-none-elf x86_64-unknown-none-elf riscv64-none-none-eabi; do
  mkdir "$out/$target"
  held "$target" TarwinABI "$root/Sources/TarwinABI"
  held "$target" TarwinSyscall "$root/Sources/TarwinSyscall"
  held "$target" TarwinSyscallExact "$root/edge/Sources/TarwinSyscallExact"
  imported "$target" KCore "$tarwin/kcore/Sources/KCore"
  imported "$target" TarwinObject "$tarwin/tarwin-object/Sources/TarwinObject"
  imported "$target" TarwinSync "$tarwin/tarwin-sync/Sources/TarwinSync"
  held "$target" TarwinObjectCalls "$root/providers/Sources/TarwinObjectCalls"
  held "$target" TarwinSyncCalls "$root/providers/Sources/TarwinSyncCalls"
  held "$target" TarwinKernelCalls "$root/providers/Sources/TarwinKernelCalls"
  held "$target" TarwinCallKernel "$root/providers/Sources/TarwinCallKernel"
  # The join to the architecture's unprivileged copy routines (section 10.3):
  # each target compiles the one conformer written for it.
  case $target in
    aarch64-*) arch=aarch64 archmodule=TarwinArchAarch64 ;;
    x86_64-*) arch=x64 archmodule=TarwinArchX64 ;;
    *) arch=rv64 archmodule=TarwinArchRv64 ;;
  esac
  imported "$target" "$archmodule" "$tarwin/tarwin-arch-$arch/Sources/$archmodule"
  held "$target" TarwinUserCopy "$root/arch-copy/Sources/TarwinUserCopy"
  # The join between the wait tables and the scheduler's propagation graph
  # (section 15.2). The scheduler's own script holds it to the profile; it is
  # optimized here as the kernel's is, because the join compiles what it
  # calls of the scheduler from the scheduler's serialized code.
  imported "$target" TarwinTime "$tarwin/tarwin-time/Sources/TarwinTime"
  imported "$target" TarwinSched "$tarwin/tarwin-sched/Sources/TarwinSched" -Osize -no-allocations
  held "$target" TarwinWaitDonation "$root/wait-donation/Sources/TarwinWaitDonation"
  # The kernel's clocks joined to the call context (sections 10.4, 17.1).
  held "$target" TarwinTimeKernel "$root/providers/Sources/TarwinTimeKernel"
  # Channel write/read and peek join the portable IPC channel machinery to
  # the system-call providers (section 16.1). The IPC modules are interfaces
  # here; tarwin-ipc's script holds their own implementations.
  imported "$target" TarwinIPC "$tarwin/tarwin-ipc/Sources/TarwinIPC"
  imported "$target" TarwinIPCChannels "$tarwin/tarwin-ipc/Sources/TarwinIPCChannels"
  held "$target" TarwinChannelCalls "$root/channel-calls/Sources/TarwinChannelCalls"
  # The completion-reservation module is an interface here; tarwin-device's
  # own scripts hold its implementation to the profile.
  imported "$target" TarwinIoCompletion "$tarwin/tarwin-device/Sources/TarwinIoCompletion"
  # The kernel-mediated stream rings of section 31's device-stream row, the
  # kernel half of Process.launch (section 11.2), the work-interval objects
  # of section 12.4 and the kernel log and trace rings of sections 28.1 and
  # 28.2 are kernel modules of this layer; their compile-only package gates
  # do not prove the context, invariant, floating-point and unwind rules.
  held "$target" TarwinStreamKernel "$root/streams/Sources/TarwinStreamKernel"
  held "$target" TarwinLaunchKernel "$root/launch/Sources/TarwinLaunchKernel"
  held "$target" TarwinWorkIntervalKernel "$root/work-intervals/Sources/TarwinWorkIntervalKernel"
  held "$target" TarwinDiagnosticsKernel "$root/diagnostics/Sources/TarwinDiagnosticsKernel"
  # The fault join names all three architecture ports' evidence in one
  # module, so every target compiles the two ports it is not beside the one
  # it is; their architecture-specific primitives activate only on their own
  # architecture. TarwinMM and TarwinMMVirt are interfaces here; tarwin-mm's
  # own script holds TarwinMM to the profile.
  case $target in
    aarch64-*) otherarchs="x64 rv64" ;;
    x86_64-*) otherarchs="aarch64 rv64" ;;
    *) otherarchs="aarch64 x64" ;;
  esac
  for otherarch in $otherarchs; do
    case $otherarch in
      aarch64) othermodule=TarwinArchAarch64 ;;
      x64) othermodule=TarwinArchX64 ;;
      *) othermodule=TarwinArchRv64 ;;
    esac
    imported "$target" "$othermodule" "$tarwin/tarwin-arch-$otherarch/Sources/$othermodule"
  done
  imported "$target" TarwinMM "$tarwin/tarwin-mm/Sources/TarwinMM"
  imported "$target" TarwinMMVirt "$tarwin/tarwin-mm/virt/Sources/TarwinMMVirt"
  held "$target" TarwinFaultJoin "$root/faults/Sources/TarwinFaultJoin"
  # The first user entry frame is architecture-specific kernel composition
  # code; each target compiles its own constructor (decision EX-220).
  case $target in
    aarch64-*) held "$target" TarwinArmBootstrap "$root/first-entry/Sources/TarwinArmBootstrap" ;;
    x86_64-*) held "$target" TarwinX64Bootstrap "$root/first-entry/Sources/TarwinX64Bootstrap" ;;
    *) held "$target" TarwinRvBootstrap "$root/first-entry/Sources/TarwinRvBootstrap" ;;
  esac
done
echo "tarwin-syscall kernel profile holds"
