#!/bin/sh
# Run the user-trap probe under QEMU: a process in the unprivileged mode makes
# system calls into the package's trap layer, dispatcher and composed providers.
#
#   run.sh [aarch64|x64|rv64 ...]
#
# Tools are looked up on PATH; SWIFTC, CLANG, LLD and OBJCOPY override them.
set -eu
here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
root=$(CDPATH= cd -- "$here/../../.." && pwd)
swiftc=${SWIFTC:-swiftc}
clang=${CLANG:-clang}
lld=${LLD:-ld.lld}
objcopy=${OBJCOPY:-llvm-objcopy}
[ $# -gt 0 ] || set -- aarch64 x64 rv64
# USER_TRAP_PROBE_WORK names a directory that keeps the built images and the
# emulator log; without it they are removed when the run ends.
if [ -n "${USER_TRAP_PROBE_WORK:-}" ]; then
    mkdir -p "$USER_TRAP_PROBE_WORK"
    work=$(CDPATH= cd -- "$USER_TRAP_PROBE_WORK" && pwd)
else
    work=$(mktemp -d)
    trap 'rm -rf "$work"' EXIT HUP INT TERM
fi

# Kernel modules both halves compile against, in dependency order.
modules="
tarwin-syscall/Sources/TarwinABI
tarwin-syscall/Sources/TarwinSyscall
kcore/Sources/KCore
tarwin-syscall/edge/Sources/TarwinSyscallEdge
tarwin-object/Sources/TarwinObject
tarwin-sync/Sources/TarwinSync
tarwin-syscall/providers/Sources/TarwinObjectCalls
tarwin-syscall/providers/Sources/TarwinSyncCalls
tarwin-syscall/providers/Sources/TarwinKernelCalls
tarwin-syscall/providers/Sources/TarwinCallKernel
"

for arch in "$@"; do
    case $arch in
        aarch64)
            target=aarch64-none-none-elf
            # The kernel half must leave floating-point and vector registers
            # alone: its entry code does not save them.
            kernelflags="-Xcc -mgeneral-regs-only"
            archflags=""
            archmodule=TarwinArchAarch64
            entryflags=""
            asmflags="-march=armv8.2-a" ;;
        x64)
            target=x86_64-unknown-none-elf
            kernelflags=""
            archflags="-Xcc -mno-red-zone"
            archmodule=TarwinArchX64
            entryflags="-ffreestanding"
            asmflags="" ;;
        rv64)
            target=riscv64-none-none-eabi
            kernelflags=""
            archflags="-Xcc -mcmodel=medany"
            archmodule=TarwinArchRv64
            # The entry assembly names extensions the assembler still calls
            # experimental; the copy routines use none of them.
            entryflags="-menable-experimental-extensions"
            asmflags="-march=rv64gc -mabi=lp64 -mno-relax" ;;
        *) echo "run.sh: unknown architecture $arch" >&2; exit 2 ;;
    esac
    expected=0
    dir="$work/$arch"
    mkdir -p "$dir"
    compile() {
        # shellcheck disable=SC2086
        nice -n 10 "$swiftc" -target "$target" -wmo -parse-as-library -O -no-allocations \
            -enable-experimental-feature Embedded -enable-experimental-feature Extern \
            -enable-experimental-feature RawLayout -enable-builtin-module \
            -Xfrontend -disable-stack-protector -Xfrontend -function-sections \
            $archflags -I "$dir" "$@"
    }
    # Then the architecture package, for its unprivileged copy routines, and
    # the join that makes them the call layer's accessors (Tarwin §10.3).
    for path in $modules "tarwin-arch-$arch/Sources/$archmodule" \
        tarwin-syscall/arch-copy/Sources/TarwinUserCopy; do
        module=${path##*/}
        if [ "$module" = TarwinSyscallEdge ]; then
            # The probe composes the embedded exact dispatcher itself. The
            # rest of the edge package is its hosted exactness oracle, whose
            # variable-length route and register models are not kernel code.
            compile -module-name "$module" -emit-module \
                -emit-module-path "$dir/$module.swiftmodule" \
                "$root/$path/Arguments.swift" "$root/$path/Errors.swift" \
                "$root/$path/ExactDispatch.swift" "$root/$path/ExactTraps.swift"
        else
            compile -module-name "$module" -emit-module \
                -emit-module-path "$dir/$module.swiftmodule" "$root/$path"/*.swift
        fi
    done

    # The process image links alone, as a separate program would.
    compile -module-name ProbeUser -c "$here/User.swift" -o "$dir/User.o"
    # shellcheck disable=SC2086
    nice -n 10 "$clang" -target "$target" $asmflags -c "$here/boot/$arch-user.S" \
        -o "$dir/user-boot.o"
    "$lld" -T "$here/boot/$arch-user.ld" --gc-sections -z max-page-size=4096 \
        -o "$dir/user.elf" "$dir/user-boot.o" "$dir/User.o"
    "$objcopy" -O binary "$dir/user.elf" "$dir/user.bin"

    # shellcheck disable=SC2086
    compile $kernelflags -module-name ProbeKernel -c "$here/Kernel.swift" -o "$dir/Kernel.o"
    # shellcheck disable=SC2086
    nice -n 10 "$clang" -target "$target" $asmflags "-DUSER_IMAGE=\"$dir/user.bin\"" \
        -c "$here/boot/$arch.S" -o "$dir/boot.o"
    # shellcheck disable=SC2086
    nice -n 10 "$clang" -target "$target" $asmflags $entryflags \
        -c "$root/tarwin-arch-$arch/Sources/${archmodule}Asm/Entry.S" -o "$dir/entry.o"
    "$lld" -T "$here/boot/$arch.ld" --gc-sections -z max-page-size=4096 \
        -o "$dir/probe.elf" "$dir/boot.o" "$dir/Kernel.o" "$dir/entry.o"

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
    if [ "$status" -ne "$expected" ] || ! grep -Fx 'USER-TRAP-PROBE-PASSED' "$dir/qemu.log" >/dev/null; then
        echo "user-trap probe: $arch failed (emulator status $status)" >&2
        exit 1
    fi
    echo "user-trap probe: $arch passed"
done
