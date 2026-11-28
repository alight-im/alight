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
# With TARWIN_KERNEL_FAULT_PROBE=1 the names end in -probe, with
# TARWIN_KERNEL_PREEMPT_PROBE=1 in -preempt, with
# TARWIN_KERNEL_OBSERVE_PROBE=1 in -observe, with
# TARWIN_KERNEL_GUARD_PROBE=1 in -guard, with
# TARWIN_KERNEL_SHOOTDOWN_PROBE=1 in -shootdown.
#
# Tools are found on PATH (SWIFTC, CLANG and LLD override them;
# TARWIN_KERNEL_CHECK_TOOL, TARWIN_STACK_DEPTH and TARWIN_IMAGE_LINK name
# built tools). Objects are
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
        # BTI landing pads at every indirect-branch target: kernel code is
        # mapped as guarded pages. General-purpose registers only (section
        # 8.1 rule 2): compiled kernel code cannot name a floating-point or
        # vector register, so only the entry assembly touches that state.
        forward="-Xcc -mbranch-protection=bti -Xcc -mgeneral-regs-only"
        vector=tarwin_aarch64_vectors
        emulation=aarch64elf; page=16384
        archdir=tarwin-arch-aarch64; archmodule=TarwinArchAarch64
        entry=tarwin_aarch64_kernel_entry ;;
    x64)
        triple=x86_64-unknown-none-elf; asmtriple=x86_64-none-elf; asmflags=
        # ENDBR64 at every indirect-branch target. The kernel entry turns
        # indirect-branch tracking on without NOTRACK, so a switch may not
        # become a jump table (its dispatch would be a NOTRACK jump). A call
        # that does not return is followed by a trap, so nothing, and no
        # reading of the image, runs on into the function placed after it.
        # No x87, MMX or SSE in compiled code (section 8.1 rule 2), and no
        # red zone, which an interrupt taken on the same stack would overwrite.
        forward="-Xcc -fcf-protection=branch -Xcc -mno-sse -Xcc -mno-sse2 -Xcc -mno-mmx -Xcc -mno-red-zone -Xllvm -min-jump-table-entries=2147483647 -Xllvm -trap-unreachable"
        vector=tarwin_x64_vector_stub_base
        emulation=elf_x86_64; page=4096
        archdir=tarwin-arch-x64; archmodule=TarwinArchX64
        entry=tarwin_x64_kernel_entry ;;
    rv64)
        triple=riscv64-none-none-eabi; asmtriple=riscv64-unknown-elf
        asmflags="-march=rv64imafdc -mabi=lp64 -menable-experimental-extensions"
        # Zicfilp landing pads at every indirect-branch target. A switch does
        # not become a jump table: the image then holds no indirect jump
        # whose targets the stack-depth check would have to be told. (The
        # RISC-V backend sets the minimum table size itself, so the x64
        # spelling has no effect here; its own option does. A maximum size
        # of zero is not enough: a function optimized for size ignores it.)
        # As on x64, a call that does not return is followed by a trap.
        forward="-Xcc -fcf-protection=branch -Xcc -march=rv64imac_zicfilp1p0 -Xcc -mabi=lp64 -Xcc -menable-experimental-extensions -Xllvm -riscv-min-jump-table-entries=2147483647 -Xllvm -max-jump-table-size=0 -Xllvm -trap-unreachable"
        vector=tarwin_rv64_trap_entry
        emulation=elf64lriscv; page=4096
        archdir=tarwin-arch-rv64; archmodule=TarwinArchRv64
        entry=tarwin_rv64_kernel_entry ;;
    *) echo "build-kernel: unknown architecture $arch" >&2; exit 2 ;;
esac

obj="$out/obj-$arch"

# TARWIN_KERNEL_FAULT_PROBE=1 builds the conformance variant of the
# composition that provokes one kernel fault after the bootstrap (see
# boot-check.sh panic). It is a separate object and a separate image; the
# kernel packages are the same objects.
variant=
defines=
if [ "${TARWIN_KERNEL_FAULT_PROBE:-0}" = 1 ]; then
    variant=-probe
    defines="-D TARWIN_KERNEL_FAULT_PROBE"
fi
# TARWIN_KERNEL_PREEMPT_PROBE=1 builds the conformance variant that runs
# two kernel threads which never yield (see boot-check.sh preempt). Its
# names end in -preempt.
if [ "${TARWIN_KERNEL_PREEMPT_PROBE:-0}" = 1 ]; then
    variant=$variant-preempt
    defines="$defines -D TARWIN_KERNEL_PREEMPT_PROBE"
fi
# TARWIN_KERNEL_OBSERVE_PROBE=1 builds the conformance variant that traces
# the preemption probe's context switches and timer interrupts and then
# provokes one kernel fault (see boot-check.sh observe). Its names end in
# -observe.
if [ "${TARWIN_KERNEL_OBSERVE_PROBE:-0}" = 1 ]; then
    variant=-observe
    defines="-D TARWIN_KERNEL_PREEMPT_PROBE -D TARWIN_KERNEL_OBSERVE_PROBE"
fi
# TARWIN_KERNEL_LOCKUP_PROBE=1 builds the conformance variant that wedges
# one processor with its interrupts masked.
if [ "${TARWIN_KERNEL_LOCKUP_PROBE:-0}" = 1 ]; then
    variant=-lockup
    defines="-D TARWIN_KERNEL_LOCKUP_PROBE"
fi
# TARWIN_KERNEL_GUARD_PROBE=1 builds the conformance variant that writes
# one byte past an allocation above 64 KiB (see boot-check.sh guard). Its
# names end in -guard.
if [ "${TARWIN_KERNEL_GUARD_PROBE:-0}" = 1 ]; then
    variant=-guard
    defines="-D TARWIN_KERNEL_GUARD_PROBE"
fi
# TARWIN_KERNEL_SHOOTDOWN_PROBE=1 builds the conformance variant that reads
# an allocation above 64 KiB on every processor, frees it and has the other
# processors read it again (see boot-check.sh shootdown; aarch64 and rv64).
# Its names end in -shootdown.
if [ "${TARWIN_KERNEL_SHOOTDOWN_PROBE:-0}" = 1 ]; then
    variant=-shootdown
    defines="-D TARWIN_KERNEL_SHOOTDOWN_PROBE"
fi
mkdir -p "$obj"

# The kernel profile's language: the same feature gates the packages build
# and are gated with, one function per section so the link keeps only what
# the kernel reaches. Every module carries the architecture's forward-edge
# landing pads (Tarwin §13.14).
# shellcheck disable=SC2086
set -- -target "$triple" -wmo -O -no-allocations -parse-as-library \
    -enable-experimental-feature Embedded -enable-experimental-feature Extern \
    -enable-experimental-feature RawLayout -enable-experimental-feature Volatile \
    -enable-builtin-module -Xfrontend -function-sections $forward -I "$obj"

# Dependency order: a module follows every module it imports. The last
# entry is the composition itself.
modules="
tarwin-syscall/Sources/TarwinABI
tarwin-syscall/Sources/TarwinSyscall
kcore/Sources/KCore
tarwin-panic/Sources/TarwinPanic
tarwin-panic/Sources/TarwinPanicEntry
tarwin-panic/Sources/TarwinWatchdogEntry
$archdir/Sources/$archmodule
tarwin-time/Sources/TarwinTime
tarwin-sched/Sources/TarwinSched
tarwin-sched/sched-kernel/Sources/TarwinSchedKernel
tarwin-object/Sources/TarwinObject
tarwin-syscall/providers/Sources/TarwinObjectCalls
tarwin-sync/Sources/TarwinSync
tarwin-sync/Sources/TarwinSyncObjects
tarwin-syscall/providers/Sources/TarwinSyncCalls
tarwin-syscall/providers/Sources/TarwinKernelCalls
tarwin-mm/Sources/TarwinMM
tarwin-mm/ports/Sources/TarwinMMPorts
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
../tessera/build/tarwin-kernel/firmware/Sources/TarwinKernelFirmware
../tessera/build/tarwin-kernel/Sources/TarwinKernel
"

objects=
stale=
failed=
for path in $modules; do
    module=${path##*/}
    source="$tarwin/$path"
    name=$module
    [ "$module" = TarwinKernel ] && name=$module$variant
    object="$obj/$name.o"
    # A module is rebuilt when it, or any module before it, changed.
    if [ -z "$stale" ] && [ -f "$object" ] && [ -f "$obj/$name.swiftmodule" ] \
        && [ -z "$(find "$source" "$here/build-kernel.sh" -newer "$object" -print | head -n 1)" ]; then
        objects="$objects $object"
        continue
    fi
    # A module that failed the profile and has not changed since fails the
    # same way: it is not compiled again and makes nothing after it stale.
    if [ -z "$stale" ] && [ -f "$obj/$name.failed" ] \
        && [ -z "$(find "$source" "$here/build-kernel.sh" -newer "$obj/$name.failed" -print | head -n 1)" ]; then
        grep -m 5 'error:' "$obj/$name.log" >&2 || true
        failed="$failed $module"
        continue
    fi
    stale=1
    echo "COMPILE $arch:$module"
    idiom=
    [ "$module" = TarwinKernel ] && idiom="$defines"
    # aarch64 is entered with the MMU off, where every data access is to
    # device memory and an unaligned one faults: no module may rely on
    # unaligned loads or stores.
    [ "$arch" = aarch64 ] && idiom="$idiom -Xcc -mstrict-align"
    # shellcheck disable=SC2086
    if "$nice" -n 10 "$swiftc" "$@" $idiom -module-name "$module" -emit-module \
        -emit-module-path "$obj/$name.swiftmodule" -c "$source"/*.swift -o "$object" \
        > "$obj/$name.log" 2>&1; then
        rm -f "$obj/$name.failed"
        # The compiler leaves an object it would write unchanged as it was;
        # the object's time is what the next run compares sources against.
        touch "$object"
        objects="$objects $object"
    else
        rm -f "$object"
        : > "$obj/$name.failed"
        grep -m 5 'error:' "$obj/$name.log" >&2 || true
        echo "build-kernel: full diagnostics in $obj/$name.log" >&2
        failed="$failed $module"
    fi
done
# A module that does not meet the kernel profile is an error. With
# TARWIN_KERNEL_PARTIAL=1 the link proceeds without it and the image is
# reported as partial; the link still fails if anything linked refers to it.
: > "$out/tarwin-kernel-$arch$variant.excluded"
if [ -n "$failed" ]; then
    echo "build-kernel: $arch modules failed the kernel-profile compile:$failed" >&2
    [ "${TARWIN_KERNEL_PARTIAL:-0}" = 1 ] || exit 1
    for module in $failed; do echo "$module"; done > "$out/tarwin-kernel-$arch$variant.excluded"
    echo "build-kernel: PARTIAL image; excluded modules listed in tarwin-kernel-$arch$variant.excluded" >&2
fi

# Tarwin §8.1: the kernel profile holds over every module of the image
# together (TARWIN-K0001 context discipline across module boundaries, the
# floating-point rule, a stated bound on every recursion, TARWIN-K0003 an
# invariant on every `unsafe`). The check reads each module as the compiler
# lowers it before optimization, with source positions; that text is kept
# beside the object and made again only when the object was. The functions
# the entry assembly enters where nothing may block are named by the
# architecture package's annotation file and held to @AnyContext as roots.
#
# kernel-profile.pending names the source files whose diagnostics were on
# main when the check, or their module, joined the build (IM-038); they are
# counted and reported, not yet refused. A diagnostic in any other file, or
# one that names no file, fails the build. An entry leaves the list when its
# file is clean.
echo "PROFILE $arch"
check=${TARWIN_KERNEL_CHECK_TOOL:-}
if [ -z "$check" ]; then
    "$nice" -n 10 swift build -j 2 -c release --package-path "$tarwin/kcore" \
        --product tarwin-kernel-check >&2
    check="$(swift build -c release --package-path "$tarwin/kcore" --show-bin-path)/tarwin-kernel-check"
fi
: > "$obj/kernel-profile.arguments"
for path in $modules; do
    module=${path##*/}
    name=$module
    [ "$module" = TarwinKernel ] && name=$module$variant
    # A module excluded from a partial image is not part of it.
    [ -f "$obj/$name.o" ] || continue
    if [ ! -f "$obj/$name.sil" ] || [ -n "$(find "$obj/$name.o" -newer "$obj/$name.sil" -print)" ]; then
        idiom=
        [ "$module" = TarwinKernel ] && idiom="$defines"
        # shellcheck disable=SC2086
        "$nice" -n 10 "$swiftc" "$@" $idiom -module-name "$module" -emit-silgen \
            -Xllvm -sil-print-debuginfo "$tarwin/$path"/*.swift -o "$obj/$name.sil.new" \
            > "$obj/$name.sil.log" 2>&1 || {
            grep -m 5 'error:' "$obj/$name.sil.log" >&2 || true
            echo "build-kernel: $module could not be lowered for the profile check; see $obj/$name.sil.log" >&2
            exit 1
        }
        mv "$obj/$name.sil.new" "$obj/$name.sil"
    fi
    printf '%s\n' --module "$module" --sil "$obj/$name.sil" >> "$obj/kernel-profile.arguments"
    for file in "$tarwin/$path"/*.swift; do
        printf '%s\n' --source "$file" >> "$obj/kernel-profile.arguments"
    done
done
for file in "$tarwin/$archdir/Sources/${archmodule}Asm/kernel-profile.annotations" \
    "$here/kernel-profile-$arch.annotations"; do
    [ -f "$file" ] && printf '%s\n' --annotations "$file" >> "$obj/kernel-profile.arguments"
done
status=0
# Paths hold no newline; one argument a line keeps any other character.
( IFS='
'
  set -f
  # shellcheck disable=SC2046
  "$check" $(cat "$obj/kernel-profile.arguments") ) 2> "$obj/kernel-profile.log" || status=$?
case $status in
    0) ;;
    1)  # A diagnostic names its file as the compiler was given it or as the
        # compiler normalized it; both are reduced to a path under the
        # packages directory, the form the pending list uses.
        awk -v packages="$packages/" -v pending="$here/kernel-profile.pending" -v arch="$arch" '
            BEGIN {
                while ((getline line < pending) > 0) {
                    sub(/[ \t]*#.*/, "", line)
                    if (line != "") listed[line] = 1
                }
            }
            /(^|: )error: / {
                file = $0
                if (file ~ /^[^:]*:[0-9]+:[0-9]+: error: /) {
                    sub(/:[0-9]+:[0-9]+: error: .*/, "", file)
                    while (sub(/\/[^\/]+\/\.\.\//, "/", file)) { }
                    if (index(file, packages) == 1) file = substr(file, length(packages) + 1)
                    if (file in listed) { count++; seen[file] = 1; next }
                }
                print; refused = 1
            }
            END {
                files = 0
                for (file in seen) files++
                if (count) printf "build-kernel: %s kernel profile: %d diagnostics in %d files listed in kernel-profile.pending are NOT YET REFUSED\n", arch, count, files
                exit refused ? 1 : 0
            }' "$obj/kernel-profile.log" >&2 || {
            echo "build-kernel: $arch breaks the kernel profile (Tarwin §8.1); all diagnostics in $obj/kernel-profile.log" >&2
            exit 1
        } ;;
    *)  cat "$obj/kernel-profile.log" >&2
        exit 1 ;;
esac

echo "ASSEMBLE $arch:${archmodule}Asm"
# shellcheck disable=SC2086
"$nice" -n 10 "$clang" --target="$asmtriple" $asmflags -c \
    "$tarwin/$archdir/Sources/${archmodule}Asm/Entry.S" -o "$obj/Entry.o"
# The memory routines compiled Swift and the Embedded Swift core library
# call (memcpy, memmove, memset, memcmp, bcmp) are the architecture
# package's (Tarwin §8.2): leaf assembly that uses no stack, since a copy
# or fill loop written in Swift is what the optimizer turns into a call to
# the routine it would be the body of.
# shellcheck disable=SC2086
"$nice" -n 10 "$clang" --target="$asmtriple" $asmflags -c \
    "$tarwin/$archdir/Sources/${archmodule}Asm/Memory.S" -o "$obj/Memory.o"
# The image defines each of the five exactly once, in that object.
for routine in memcpy memmove memset memcmp bcmp; do
    "$objdump" -t "$obj/Memory.o" | grep -q " g .* $routine\$" \
        || { echo "build-kernel: $archdir defines no $routine" >&2; exit 1; }
done
echo "ASSEMBLE $arch:TarwinKernelAsm"
# shellcheck disable=SC2086
"$nice" -n 10 "$clang" --target="$asmtriple" $asmflags -c \
    "$here/Sources/TarwinKernelAsm/Platform.S" -o "$obj/Platform.o"

# The code that rebases the global offset table runs before the table is
# usable, so it must not reach anything through it (see ImageBoundaries.swift).
if "$objdump" -r "$obj/TarwinKernel$variant.o" | awk '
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
    "$obj/Entry.o" "$obj/Memory.o" "$obj/Platform.o" $objects -o "$out/tarwin-kernel-$arch$variant.elf"

# Tarwin §8.3: the deepest call path of the linked image, from every entry
# the processor or the entry assembly gives control to, may use at most 80%
# of a kernel stack (TARWIN-K0002). The architecture package's tool reads
# frames and calls from the image itself; what the instructions cannot state
# is in the entry assembly's annotation file and in the composition's, and
# an indirect call, an unbounded cycle or an annotation naming a symbol the
# image lacks fails the build as an over-deep path does.
if [ -f "$here/stack-depth-$arch.annotations" ]; then
    echo "STACK $arch"
    depth=${TARWIN_STACK_DEPTH:-}
    if [ -z "$depth" ]; then
        "$nice" -n 10 swift build -j 2 --package-path "$tarwin/$archdir" \
            --product "tarwin-stack-depth-$arch" >&2
        depth="$(swift build --package-path "$tarwin/$archdir" --show-bin-path)/tarwin-stack-depth-$arch"
    fi
    cat "$tarwin/$archdir/Sources/${archmodule}Asm/stack-depth.annotations" \
        "$here/stack-depth-$arch.annotations" > "$obj/stack-depth.annotations"
    "$depth" "$out/tarwin-kernel-$arch$variant.elf" --annotations "$obj/stack-depth.annotations"
else
    # An architecture whose composition has not stated its stack facts.
    echo "build-kernel: $arch stack depth NOT CHECKED (TARWIN-K0002): no stack-depth-$arch.annotations" >&2
fi

# Section 8.1 rule 2 on the whole link: outside the entry routines that
# save and restore it, nothing names a floating-point or vector register.
# The rule is architectural on every target; each port's script reads its
# own instruction set and floating-point exemption list.
echo "REGISTERS $arch"
OBJDUMP=$objdump sh "$tarwin/$archdir/tests/check-image-general-registers.sh" \
    "$out/tarwin-kernel-$arch$variant.elf"

# Indirect-branch tracking runs without NOTRACK: an untracked indirect jump
# anywhere in the image would be a control-protection fault when taken.
if [ "$arch" = x64 ] && "$objdump" -d --no-show-raw-insn "$out/tarwin-kernel-$arch$variant.elf" | grep -q notrack; then
    echo "build-kernel: the image holds a NOTRACK indirect branch" >&2
    exit 1
fi

echo "IMAGE $arch"
linker=${TARWIN_IMAGE_LINK:-}
if [ -z "$linker" ]; then
    "$nice" -n 10 swift build -j 2 -c release --package-path "$tarwin/tarwin-image" \
        --product tarwin-image-link >&2
    linker="$(swift build -c release --package-path "$tarwin/tarwin-image" --show-bin-path)/tarwin-image-link"
fi
# Every code pointer the image stores names a landing pad, except the two it
# never branches to: the address the processor enters by exception and the
# boundary of the code.
unbranched=
for symbol in "$vector" __tarwin_image_code_start; do
    at=$("$objdump" -t "$out/tarwin-kernel-$arch$variant.elf" | awk -v name="$symbol" '$NF == name { print $1; exit }')
    if [ -z "$at" ]; then
        echo "build-kernel: the image has no $symbol" >&2
        exit 1
    fi
    unbranched="${unbranched:+$unbranched,}$at"
done
"$linker" "$arch" "$out/tarwin-kernel-$arch$variant.elf" "$out/tarwin-kernel-$arch$variant.img" --train "$train" \
    --landing-pads required --not-branched "$unbranched"
