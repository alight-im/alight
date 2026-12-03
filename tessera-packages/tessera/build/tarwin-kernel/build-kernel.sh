#!/bin/sh
# Compose the Tarwin kernel: compile every kernel package as Embedded Swift
# for one architecture, assemble the architecture entry, link them position
# independent into one image and convert that link into the Tessera-profile
# kernel image of Tarwin §7.5.
#
#   build-kernel.sh <aarch64|x64|rv64> <output-directory> [train Y.M.W]
#
# Output: <output-directory>/tarwin-kernel-<arch>.elf  (intermediate link)
#         <output-directory>/tarwin-kernel-<arch>.img  (unsigned kernel image)
#
# Tools are found on PATH (SWIFTC, CLANG and LLD override them). Objects are
# reused when no source of their module or of an earlier module changed.
set -eu
here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
packages=$(CDPATH= cd -- "$here/../../.." && pwd)
tarwin="$packages/tarwin"

[ $# -ge 2 ] || { echo "usage: build-kernel.sh <aarch64|x64|rv64> <output-directory> [train]" >&2; exit 2; }
arch=$1
mkdir -p "$2"
out=$(CDPATH= cd -- "$2" && pwd)
train=${3:-26.11.1}

tool() {
    found=$(command -v -- "$1" 2>/dev/null || true)
    [ -n "$found" ] || { echo "build-kernel: $1 is required on PATH" >&2; exit 2; }
    printf '%s\n' "$found"
}
swiftc=$(tool "${SWIFTC:-swiftc}")
clang=$(tool "${CLANG:-clang}")
lld=$(tool "${LLD:-ld.lld}")
objdump=$(tool "${OBJDUMP:-llvm-objdump}")
nice=$(tool nice)

case $arch in
    aarch64)
        triple=aarch64-none-none-elf; asmtriple=aarch64-none-elf; asmflags=
        emulation=aarch64elf; page=16384
        archdir=tarwin-arch-aarch64; archmodule=TarwinArchAarch64
        entry=tarwin_aarch64_kernel_entry ;;
    x64)
        triple=x86_64-unknown-none-elf; asmtriple=x86_64-none-elf; asmflags=
        emulation=elf_x86_64; page=4096
        archdir=tarwin-arch-x64; archmodule=TarwinArchX64
        entry=tarwin_x64_kernel_entry ;;
    rv64)
        triple=riscv64-none-none-eabi; asmtriple=riscv64-unknown-elf
        asmflags="-march=rv64imafdc -mabi=lp64 -menable-experimental-extensions"
        emulation=elf64lriscv; page=4096
        archdir=tarwin-arch-rv64; archmodule=TarwinArchRv64
        entry=tarwin_rv64_kernel_entry ;;
    *) echo "build-kernel: unknown architecture $arch" >&2; exit 2 ;;
esac

obj="$out/obj-$arch"
mkdir -p "$obj"

# The kernel profile's language: the same feature gates the packages build
# and are gated with, one function per section so the link keeps only what
# the kernel reaches.
set -- -target "$triple" -wmo -O -no-allocations -parse-as-library \
    -enable-experimental-feature Embedded -enable-experimental-feature Extern \
    -enable-experimental-feature RawLayout -enable-experimental-feature Volatile \
    -enable-builtin-module -Xfrontend -function-sections -I "$obj"

# Dependency order: a module follows every module it imports. The last
# entry is the composition itself.
modules="
tarwin-syscall/Sources/TarwinABI
tarwin-syscall/Sources/TarwinSyscall
kcore/Sources/KCore
$archdir/Sources/$archmodule
tarwin-time/Sources/TarwinTime
tarwin-sched/Sources/TarwinSched
tarwin-object/Sources/TarwinObject
tarwin-syscall/providers/Sources/TarwinObjectCalls
tarwin-sync/Sources/TarwinSync
tarwin-sync/Sources/TarwinSyncObjects
tarwin-syscall/providers/Sources/TarwinSyncCalls
tarwin-syscall/providers/Sources/TarwinKernelCalls
tarwin-mm/Sources/TarwinMM
tarwin-boot/Sources/TarwinBoot
../tessera/build/tarwin/Sources/TarwinBootstrap
tarwin-security/Sources/TarwinSecurity
tarwin-loader/Sources/TarwinLoader
tarwin-security/random/Sources/TarwinRandomCore
tarwin-security/random/Sources/TarwinKernelRandom
tarwin-security/random/Sources/TarwinProcessKeys
tarwin-security/random/Sources/TarwinRandomCalls
tarwin-task/Sources/TarwinTaskCore
tarwin-ipc/Sources/TarwinIPC
tarwin-ipc/Sources/TarwinIPCChannels
tarwin-syscall/channel-calls/Sources/TarwinChannelCalls
tarwin-ipc/Sources/TarwinIPCObservers
tarwin-hv/Sources/TarwinHV
tarwin-hv/Sources/TarwinHVCalls
tarwin-probe/Sources/TarwinProbe
tarwin-probe/Sources/TarwinProbeSecurity
tarwin-trace/Sources/TarwinTrace
tarwin-trace/debug-image/Sources/TarwinDebugImage
tarwin-device/Sources/TarwinIoCompletion
tarwin-device/Sources/TarwinDevice
tarwin-block/Sources/TarwinBlockWire
tarwin-block/Sources/TarwinBlock
tarwin-net/Sources/TarwinNetWire
tarwin-net/Sources/TarwinNet
tarwin-gpu/Sources/TarwinGPU
tarwin-power/Sources/TarwinPower
trfs/Sources/TarwinFsWire
trfs/Sources/TRFS
tarwin-image/Sources/TarwinImage
../tessera/build/tarwin-kernel/Sources/TarwinKernel
"

objects=
stale=
failed=
for path in $modules; do
    module=${path##*/}
    source="$tarwin/$path"
    object="$obj/$module.o"
    # A module is rebuilt when it, or any module before it, changed.
    if [ -z "$stale" ] && [ -f "$object" ] && [ -f "$obj/$module.swiftmodule" ] \
        && [ -z "$(find "$source" "$here/build-kernel.sh" -newer "$object" -print | head -n 1)" ]; then
        objects="$objects $object"
        continue
    fi
    stale=1
    echo "COMPILE $arch:$module"
    # The composition defines memcpy, memmove and memset as loops; the
    # optimizer must not recognize those loops and turn each into a call to
    # the function it is the body of.
    idiom=
    [ "$module" = TarwinKernel ] && idiom="-Xllvm -disable-loop-idiom-all"
    # aarch64 is entered with the MMU off, where every data access is to
    # device memory and an unaligned one faults: no module may rely on
    # unaligned loads or stores.
    [ "$arch" = aarch64 ] && idiom="$idiom -Xcc -mstrict-align"
    # shellcheck disable=SC2086
    if "$nice" -n 10 "$swiftc" "$@" $idiom -module-name "$module" -emit-module \
        -emit-module-path "$obj/$module.swiftmodule" -c "$source"/*.swift -o "$object" \
        > "$obj/$module.log" 2>&1; then
        objects="$objects $object"
    else
        rm -f "$object"
        grep -m 5 'error:' "$obj/$module.log" >&2 || true
        echo "build-kernel: full diagnostics in $obj/$module.log" >&2
        failed="$failed $module"
    fi
done
# A module that does not meet the kernel profile is an error. With
# TARWIN_KERNEL_PARTIAL=1 the link proceeds without it and the image is
# reported as partial; the link still fails if anything linked refers to it.
: > "$out/tarwin-kernel-$arch.excluded"
if [ -n "$failed" ]; then
    echo "build-kernel: $arch modules failed the kernel-profile compile:$failed" >&2
    [ "${TARWIN_KERNEL_PARTIAL:-0}" = 1 ] || exit 1
    for module in $failed; do echo "$module"; done > "$out/tarwin-kernel-$arch.excluded"
    echo "build-kernel: PARTIAL image; excluded modules listed in tarwin-kernel-$arch.excluded" >&2
fi

echo "ASSEMBLE $arch:${archmodule}Asm"
# shellcheck disable=SC2086
"$nice" -n 10 "$clang" --target="$asmtriple" $asmflags -c \
    "$tarwin/$archdir/Sources/${archmodule}Asm/Entry.S" -o "$obj/Entry.o"

# The code that rebases the global offset table runs before the table is
# usable, so it must not reach anything through it (see ImageBoundaries.swift).
if "$objdump" -r "$obj/TarwinKernel.o" | awk '
    /^RELOCATION RECORDS FOR/ {
        early = ($0 ~ /tarwin_kernel_bootstrap|tarwin_kernel_rebase_offsets|rebaseGlobalOffsetsToPlacement/)
    }
    early && /GOT|__stack_chk_guard/ { found = 1 }
    END { exit found ? 0 : 1 }'
then
    echo "build-kernel: the first kernel code references the global offset table" >&2
    exit 1
fi

echo "LINK $arch"
# A static position-independent link at image base zero. `-z text` refuses
# text relocations; unresolved symbols are errors, never dynamic imports.
# shellcheck disable=SC2086
"$nice" -n 10 "$lld" -m "$emulation" -pie --no-dynamic-linker -z text -z norelro \
    -z max-page-size="$page" -z common-page-size="$page" --gc-sections \
    --no-undefined --no-allow-shlib-undefined --build-id=none \
    --defsym PAGE="$page" -e "$entry" -T "$here/kernel.ld" \
    "$obj/Entry.o" $objects -o "$out/tarwin-kernel-$arch.elf"

echo "IMAGE $arch"
linker=${TARWIN_IMAGE_LINK:-}
if [ -z "$linker" ]; then
    "$nice" -n 10 swift build -j 2 -c release --package-path "$tarwin/tarwin-image" \
        --product tarwin-image-link >&2
    linker="$(swift build -c release --package-path "$tarwin/tarwin-image" --show-bin-path)/tarwin-image-link"
fi
"$linker" "$arch" "$out/tarwin-kernel-$arch.elf" "$out/tarwin-kernel-$arch.img" --train "$train"
