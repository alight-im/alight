#!/bin/sh
# Run the LibTessera target probe under QEMU: a process in the unprivileged
# mode calls typed LibTessera methods through `LibTessera<NativeHardwareGate>`
# and the kernel's trap decoder, dispatcher and call providers answer them.
#
#   run.sh [aarch64|x64|rv64 ...]
#
# The machine bring-up (boot code, page tables, trap entry, the process's
# start-up stub) is tarwin-syscall's user-trap probe's; this probe supplies
# both Swift halves and the process image's layout.
set -eu
here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
tests=$(CDPATH= cd -- "$here/.." && pwd)
. "$tests/embedded.sh"
boot="$tarwin/tarwin-syscall/tests/UserTrapProbe/boot"
[ $# -gt 0 ] || set -- aarch64 x64 rv64
# LIBTESSERA_PROBE_WORK names a directory that keeps the built images and the
# emulator log; without it they are removed when the run ends.
if [ -n "${LIBTESSERA_PROBE_WORK:-}" ]; then
    mkdir -p "$LIBTESSERA_PROBE_WORK"
    work=$(CDPATH= cd -- "$LIBTESSERA_PROBE_WORK" && pwd)
else
    work=$(mktemp -d)
    trap 'rm -rf "$work"' EXIT HUP INT TERM
fi

# Kernel modules the kernel half compiles against, after TarwinABI.
kernel_modules="
tarwin-syscall/Sources/TarwinSyscall
kcore/Sources/KCore
tarwin-object/Sources/TarwinObject
tarwin-sync/Sources/TarwinSync
tarwin-syscall/providers/Sources/TarwinObjectCalls
tarwin-syscall/providers/Sources/TarwinSyncCalls
tarwin-syscall/providers/Sources/TarwinKernelCalls
tarwin-syscall/providers/Sources/TarwinCallKernel
tarwin-time/deep/Sources/TarwinTimeDeep
tarwin-sched/Sources/TarwinSched
tarwin-sched/sched-kernel/Sources/TarwinSchedKernel
tarwin-security/random/Sources/TarwinRandomCalls
tarwin-ipc/Sources/TarwinIPCChannels
tarwin-syscall/channel-calls/Sources/TarwinChannelCalls
tarwin-ipc/Sources/TarwinIPCObservers
tarwin-ipc/kernel/Sources/TarwinIPCKernel
tarwin-mm/Sources/TarwinMM
tarwin-mm/calls/Sources/TarwinMMCalls
"

"${HOST_SWIFTC:-$swiftc}" -parse-as-library "$native/variants/GateVariants.swift" \
    "$native/CallNumbers.swift" -o "$work/gate-generator"

for arch in "$@"; do
    target_of "$arch"
    expected=0
    dir="$work/$arch"
    mkdir -p "$dir"
    build_library_modules
    # Then the architecture package, for its unprivileged copy routines, and
    # the join that makes them the call layer's accessors (Tarwin §10.3).
    for path in $kernel_modules "tarwin-arch-$arch/Sources/$archmodule" \
        tarwin-syscall/arch-copy/Sources/TarwinUserCopy; do
        compile -module-name "${path##*/}" -emit-module \
            -emit-module-path "$dir/${path##*/}.swiftmodule" "$tarwin/$path"/*.swift
    done

    # The process image links alone, as a separate program would. Its only
    # in-library system-call instruction is LibTessera's generated gate.
    case $arch in x64) isa=x86_64 ;; rv64) isa=riscv64 ;; *) isa=$arch ;; esac
    "$work/gate-generator" "$isa" >"$dir/gate.ll"
    # shellcheck disable=SC2086
    nice -n 10 "$clang" -target "$target" $asmflags -O2 -Wno-override-module \
        -c "$dir/gate.ll" -o "$dir/gate.o"
    compile -module-name ProbeUser -c "$here/User.swift" "$here/Shared.swift" -o "$dir/User.o"
    # shellcheck disable=SC2086
    nice -n 10 "$clang" -target "$target" $asmflags -c "$boot/$arch-user.S" -o "$dir/user-boot.o"
    # The C helper takes the code model the Swift code of the image has.
    cflags=$(printf '%s' "$archflags" | sed 's/-Xcc //g')
    # shellcheck disable=SC2086
    nice -n 10 "$clang" -target "$target" $asmflags $cflags -O2 -ffreestanding \
        -c "$here/inherited.c" -o "$dir/inherited.o"
    # The counter read of the time page: LibTessera's one instruction, which
    # the process and the kernel half both link.
    # shellcheck disable=SC2086
    nice -n 10 "$clang" -target "$target" $asmflags \
        -c "$tarwin/libtessera/Sources/LibTesseraCounter/counter.S" -o "$dir/counter.o"
    "$lld" -T "$here/user-$arch.ld" --gc-sections -z max-page-size=4096 \
        -o "$dir/user.elf" "$dir/user-boot.o" "$dir/User.o" "$dir/inherited.o" "$dir/gate.o" \
        "$dir/counter.o"
    "$objcopy" -O binary "$dir/user.elf" "$dir/user.bin"

    # The probe kernel is harness composition, not a production module. Its
    # specialization of the IPC kernel's generic ring-channel context trips
    # the strict allocation checker even though the freestanding link remains
    # the test of whether any allocation was truly emitted; keep every production
    # module under the checker and let the link police this harness module.
    # shellcheck disable=SC2086
    compile_without_allocation_check $kernelflags -module-name ProbeKernel -c "$here/Kernel.swift" "$here/Shared.swift" \
        -o "$dir/Kernel.o"
    # shellcheck disable=SC2086
    nice -n 10 "$clang" -target "$target" $asmflags "-DUSER_IMAGE=\"$dir/user.bin\"" \
        -c "$boot/$arch.S" -o "$dir/boot.o"
    # shellcheck disable=SC2086
    nice -n 10 "$clang" -target "$target" $asmflags $entryflags \
        -c "$tarwin/tarwin-arch-$arch/Sources/${archmodule}Asm/Entry.S" -o "$dir/entry.o"
    # shellcheck disable=SC2086
    nice -n 10 "$clang" -target "$target" $asmflags -c "$here/machine.S" -o "$dir/machine.o"
    "$lld" -T "$boot/$arch.ld" --gc-sections -z max-page-size=4096 \
        -o "$dir/probe.elf" "$dir/boot.o" "$dir/Kernel.o" "$dir/entry.o" "$dir/machine.o" \
        "$dir/counter.o"

    case $arch in
        aarch64)
            emulator="qemu-system-aarch64 -machine virt,gic-version=3 -cpu max -accel tcg
                -smp 1 -m 128M -nodefaults -nographic -serial none -monitor none
                -semihosting-config enable=on,target=native -kernel $dir/probe.elf" ;;
        rv64)
            emulator="qemu-system-riscv64 -machine virt -cpu rv64 -accel tcg -smp 1 -m 128M
                -nodefaults -nographic -serial stdio -monitor none -kernel $dir/probe.elf" ;;
        x64)
            # isa-debug-exit ends the run with status (value << 1) | 1.
            expected=33
            emulator="qemu-system-x86_64 -machine q35 -cpu max -accel tcg -smp 1 -m 128
                -display none -nodefaults -monitor none -no-reboot -serial stdio
                -device isa-debug-exit,iobase=0xf4,iosize=0x04 -kernel $dir/probe.elf" ;;
    esac
    set +e
    # shellcheck disable=SC2086
    timeout 20s $emulator >"$dir/qemu.log" 2>&1
    status=$?
    set -e
    cat "$dir/qemu.log"
    if [ "$status" -ne "$expected" ] || ! grep -Fx 'LIBTESSERA-PROBE-PASSED' "$dir/qemu.log" >/dev/null; then
        echo "LibTessera target probe: $arch failed (emulator status $status)" >&2
        exit 1
    fi
    echo "LibTessera target probe: $arch passed"
done
