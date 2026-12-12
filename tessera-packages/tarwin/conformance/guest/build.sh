#!/bin/sh
# Build the three-architecture conformance guest: the freestanding image the
# QEMU suite adapter boots as `<build>.<arch>.elf`.
#
#   build.sh <build> <image-directory> [aarch64|x64|rv64 ...]
#
# The image links the kernel packages it exercises from source, with the same
# Embedded Swift language mode the kernel is built in, so an on-target case
# runs the code a kernel image would run rather than a host build of it.
# Tools are looked up on PATH; SWIFTC, CLANG and LLD override them.
set -eu
here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
root=$(CDPATH= cd -- "$here/../.." && pwd)
. "$here/../swiftq.sh"
if [ $# -lt 2 ]; then
    echo "usage: build.sh <build> <image-directory> [aarch64|x64|rv64 ...]" >&2
    exit 2
fi
build=$1
images=$2
shift 2
[ $# -gt 0 ] || set -- aarch64 x64 rv64
# The build identifier is spliced into Swift source and a file name; the
# adapter accepts exactly this alphabet for it.
case $build in
    ''|*[!A-Za-z0-9._-]*) echo "build.sh: invalid build identifier" >&2; exit 2 ;;
esac
tool() {
    override=$1
    name=$2
    if [ -n "$override" ]; then
        case $override in
            */*) [ -x "$override" ] && { echo "$override"; return; } ;;
            *) command -v -- "$override" 2>/dev/null && return ;;
        esac
    else
        command -v -- "$name" 2>/dev/null && return
    fi
    echo "build.sh: $name is required" >&2
    exit 2
}
swiftc=$(tool "${SWIFTC:-}" swiftc)
clang=$(tool "${CLANG:-}" clang)
lld=$(tool "${LLD:-}" ld.lld)
mkdir -p "$images"
# TARWIN_GUEST_CACHE names a directory that keeps compiled kernel modules
# between builds; a module is recompiled when one of its sources, or a module
# compiled before it, is newer. Without it every build starts from nothing.
cache=${TARWIN_GUEST_CACHE:-}
if [ -n "$cache" ]; then
    mkdir -p "$cache"
    work=$(CDPATH= cd -- "$cache" && pwd)
else
    work=$(mktemp -d)
    trap 'rm -rf "$work"' EXIT
fi

# True when a path under the given roots is newer than the product named
# first. A search that fails counts as newer: an unreadable source tree must
# never leave an old product in use.
newer() {
    product=$1
    shift
    found=$(find "$@" -newer "$product" -print -quit) || return 0
    [ -n "$found" ]
}

# Kernel modules the on-target cases exercise, in dependency order.
kernel_modules="
tarwin-syscall/Sources/TarwinABI
tarwin-syscall/Sources/TarwinSyscall
kcore/Sources/KCore
tarwin-time/Sources/TarwinTime
tarwin-boot/Sources/TarwinBoot
tarwin-sched/Sources/TarwinSched
tarwin-object/Sources/TarwinObject
tarwin-sync/Sources/TarwinSync
tarwin-syscall/providers/Sources/TarwinObjectCalls
tarwin-syscall/providers/Sources/TarwinSyncCalls
tarwin-syscall/providers/Sources/TarwinKernelCalls
tarwin-syscall/providers/Sources/TarwinCallKernel
tarwin-syscall/providers/Sources/TarwinTimeKernel
tarwin-syscall/diagnostics/Sources/TarwinDiagnosticsKernel
tarwin-trace/Sources/TarwinTrace
tarwin-trace/debug-image/Sources/TarwinDebugImage
tarwin-security/Sources/TarwinSecurity
tarwin-loader/Sources/TarwinLoader
tarwin-security/random/Sources/TarwinRandomCore
tarwin-security/random/Sources/TarwinKernelRandom
tarwin-security/random/Sources/TarwinRandomCalls
tarwin-ipc/Sources/TarwinIPC
tarwin-ipc/Sources/TarwinIPCChannels
tarwin-ipc/Sources/TarwinIPCObservers
tarwin-syscall/channel-calls/Sources/TarwinChannelCalls
tarwin-sched/sched-kernel/Sources/TarwinSchedKernel
tarwin-ipc/kernel/Sources/TarwinIPCKernel
tarwin-mm/Sources/TarwinMM
tarwin-task/Sources/TarwinTaskCore
tarwin-hv/Sources/TarwinHV
tarwin-probe/Sources/TarwinProbe
tarwin-probe/Sources/TarwinProbeSecurity
tarwin-probe/Sources/TarwinProbeEntries
tarwin-probe/probe-kernel/Sources/TarwinProbeKernel
tarwin-probe/verified/Sources/TarwinProbeVerified
tarwin-power/Sources/TarwinPower
tarwin-gpu/Sources/TarwinGPU
tarwin-device/Sources/TarwinIoCompletion
tarwin-device/Sources/TarwinDevice
tarwin-net/tcp/Sources/TarwinTCP
tarwin-block/Sources/TarwinBlockWire
tarwin-block/Sources/TarwinBlock
trfs/Sources/TarwinFsWire
trfs/Sources/TRFS
trfs/Sources/TRFSBlock
trfs/Sources/TRFSCpuAes
drivers/tvgpu/Sources/TvGpuGuest
tarwin-gpu/kmetal-driver/Sources/TarwinKMetal
tarwin-gpu/kmetal-driver/Sources/TarwinKMetalTvGpu
"

# The image the Loader and code signing cases judge: the signed initial
# process of the loader's interoperability boot set, the bytes the loader's
# own tests authenticate, with the root certificate of its chain written
# beside it for the cases to pin. The loader package owns the archive and the
# host program that reads it.
loader_extract="$root/tarwin-loader/tests/LoaderExecutionProbe/Extract.swift"
loader_archive="$root/tarwin-loader/w0/Tests/TarwinW0Tests/InteropW1/TEST-ONLY.TIR"
loader_fixture="$work/loader-fixture"
mkdir -p "$loader_fixture"
if [ ! -s "$loader_fixture/loader-image.elf" ] || [ ! -s "$loader_fixture/loader-root.der" ] \
    || newer "$loader_fixture/loader-image.elf" "$loader_extract" "$loader_archive" \
        "$here/build.sh"; then
    rm -f "$loader_fixture/loader-image.elf" "$loader_fixture/loader-root.der"
    tarwin_conformance_compile "$swiftc" -O "$loader_extract" -o "$loader_fixture/extract"
    "$loader_fixture/extract" "$loader_archive" \
        "$loader_fixture/loader-image.elf" "$loader_fixture/loader-root.der"
fi

# x64 and rv64 carry an image of their own machine. The loader package's
# probe-fixture host tool lays each out and signs it with the probe-only
# identity, and writes nothing the kernel loader does not itself admit.
probe_fixture_scratch="$work/probe-fixture-build"
probe_fixture_tool="$probe_fixture_scratch/release/probe-fixture"
if [ ! -x "$probe_fixture_tool" ] \
    || newer "$probe_fixture_tool" "$root/tarwin-loader/Sources" "$root/tarwin-loader/Package.swift" \
        "$root/tarwin-security/Sources" "$here/build.sh"; then
    rm -rf "$probe_fixture_scratch"
    tarwin_conformance_compile swift build --package-path "$root/tarwin-loader" \
        --scratch-path "$probe_fixture_scratch" -c release -j 2 \
        --product probe-fixture >&2
fi

# The Probes cases enter compiled probes: the probe compiler, built for this
# host, verifies and links probes/*.swift for each architecture below.
probe_compiler="$root/tarwin-probe/compiler"
tarwin_conformance_compile swift build -j 2 --package-path "$probe_compiler" \
    --product tarwin-probe-build >&2
probe_build=$(tarwin_conformance_compile swift build --package-path "$probe_compiler" --show-bin-path)/tarwin-probe-build
# Compile one probe for $arch: its name in the image, its hook, its source,
# then its maps. Leaves the text and, for boot/probe-fixture.S, the entry's
# offset in the text and the verified worst-case cost. The wide-ring probe is
# part of the maps-and-rings evidence: its 9- and 256-byte records exercise
# the distinct wide helper, including a partial final word and the complete
# thirty-two-word vector.
probe_image() {
    name=$1
    hook=$2
    source=$3
    shift 3
    # A probe is compiled again when its source, the compiler or this script
    # is newer than its text.
    if [ -s "$dir/probe-$name.inc" ] && [ -s "$dir/probe-$name.bin" ] \
        && ! newer "$dir/probe-$name.bin" "$here/probes" "$probe_compiler/Sources" \
            "$probe_compiler/kit" "$root/tarwin-probe/Sources/TarwinProbe" "$here/build.sh"; then
        return 0
    fi
    rm -f "$dir/probe-$name.inc" "$dir/probe-$name.bin"
    report=$(tarwin_conformance_swiftq "$probe_build" --architecture "$arch" --hook "$hook" \
        --kit "$probe_compiler/kit/ProbeKit.swift" "$@" \
        --output "$dir/probe-$name.bin" "$source")
    echo "$report" | sed -n 's/^entry \([0-9][0-9]*\) bytes [0-9]* cost \([0-9][0-9]*\) .*/    .quad \1, \2/p' \
        > "$dir/probe-$name.inc"
    [ -s "$dir/probe-$name.inc" ] || {
        echo "build.sh: the probe compiler reported no entry for $name" >&2; exit 1; }
}
# Compile the signed native probe fixture for $arch. The signed output is
# the exact canonical-ELF-plus-detached-hybrid-signature byte string a
# Probe.attach call carries; the public keys are the compile service's
# concatenated Ed25519 and ML-DSA-65 identity halves in verification order.
# The seed is evidence material of this build only and is erased after use.
signed_probe_image() {
    if [ -s "$dir/probe-signed.wire" ] && [ -s "$dir/probe-signed.keys" ] \
        && ! newer "$dir/probe-signed.wire" "$here/probes/signed.swift" \
            "$probe_compiler/Sources" "$probe_compiler/kit" \
            "$probe_compiler/Package.swift" \
            "$root/tarwin-probe/Sources/TarwinProbe" \
            "$root/tarwin-probe/Sources/TarwinProbeSecurity" \
            "$root/tarwin-security/Sources/TarwinSecurity" "$here/build.sh"; then
        return 0
    fi
    rm -f "$dir/probe-signed.wire" "$dir/probe-signed.keys" "$dir/probe-signed.bin"
    (umask 077; dd if=/dev/urandom of="$dir/probe-signed-seed" bs=32 count=1 2>/dev/null)
    if ! report=$(tarwin_conformance_swiftq "$probe_build" --architecture "$arch" \
        --hook tracepoint --kit "$probe_compiler/kit/ProbeKit.swift" \
        --map array:64:8 --map ring:1024:16 --map hash:1024:24 \
        --signed-output "$dir/probe-signed.wire" \
        --device-seed "$dir/probe-signed-seed" \
        --hook-identifier 77 --train 26.11.1 --hardening minimum \
        --public-keys-output "$dir/probe-signed.keys" \
        --output "$dir/probe-signed.bin" "$here/probes/signed.swift"); then
        rm -f "$dir/probe-signed-seed"
        echo "build.sh: the signed probe fixture did not compile" >&2
        exit 1
    fi
    rm -f "$dir/probe-signed-seed"
    [ -s "$dir/probe-signed.wire" ] && [ -s "$dir/probe-signed.keys" ] || {
        echo "build.sh: the probe compiler did not emit the signed fixture" >&2; exit 1; }
}

# The observing probe for one hook: its name, its hook and the hook's lanes.
record_image() {
    sed "s/let lanes = 4 /let lanes = $3 /" "$here/probes/record.swift" \
        > "$dir/probe-$1.swift"
    probe_image "$1" "$2" "$dir/probe-$1.swift" --map array:16:8 --map ring:64:32
}

allocating=
for arch in "$@"; do
    case $arch in
        aarch64)
            target=aarch64-none-none-elf
            # The image runs with the MMU off, where an unaligned access is
            # not architecturally guaranteed.
            archflags="-Xcc -mstrict-align"
            asmflags="-march=armv8.2-a"
            # The doorbell case runs a kernel and a client under the image and
            # uses the architecture port's own leaf encodings for them.
            # The restart case (check-device-restart-guest.sh) runs the block
            # layer, the restart composition and the virtio block driver
            # against the machine's virtio function. The hot-plug case
            # (check-device-hotplug-guest.sh) adds firmware's placement of a
            # hot-plugged card's BARs.
            archmodules="tarwin-arch-aarch64/Sources/TarwinArchAarch64
tarwin-device/kernel/Sources/TarwinDeviceKernel
tarwin-device/Sources/TarwinFirmware
tarwin-block/Sources/TarwinBlockWire
tarwin-block/Sources/TarwinBlock
tarwin-net/Sources/TarwinNetWire
tarwin-net/Sources/TarwinNet
tarwin-device/restart-paths/Sources/TarwinDeviceRestartPaths
drivers/virtio/Sources/VirtioGuest
drivers/virtio/Sources/VirtioBlockService" ;;
        x64)
            target=x86_64-unknown-none-elf
            archflags="-Xcc -mno-red-zone"
            asmflags=""
            # As on aarch64, for the doorbell case's kernel and client.
            archmodules="tarwin-arch-x64/Sources/TarwinArchX64" ;;
        rv64)
            target=riscv64-none-none-eabi
            archflags="-Xcc -mcmodel=medany"
            asmflags="-march=rv64gc -mabi=lp64 -mno-relax"
            # As on aarch64, for the doorbell case's kernel and client.
            archmodules="tarwin-arch-rv64/Sources/TarwinArchRv64" ;;
        *) echo "build.sh: unknown architecture $arch" >&2; exit 2 ;;
    esac
    dir="$work/$arch"
    modules="$kernel_modules $archmodules"
    mkdir -p "$dir"
    stale=
    compile() {
        # shellcheck disable=SC2086
        tarwin_conformance_compile "$swiftc" -target "$target" -wmo -parse-as-library \
            -enable-experimental-feature Embedded -enable-experimental-feature Extern \
            -enable-experimental-feature RawLayout -enable-experimental-feature Volatile \
            -enable-builtin-module -Xfrontend -disable-stack-protector \
            -Xfrontend -function-sections $archflags -I "$dir" "$@"
    }
    for path in $modules; do
        module=${path##*/}
        built="$dir/$module.swiftmodule"
        if [ -z "$stale" ] && [ -f "$built" ] \
            && ! newer "$built" "$root/$path" "$here/build.sh"; then
            [ ! -f "$dir/$module.allocates" ] || allocating="$allocating $arch:$module"
            continue
        fi
        stale=yes
        rm -f "$dir/$module.allocates"
        packageflags=
        set -- "$root/$path"/*.swift
        case $module in
            TarwinNet)
                # The kernel-profile part of the module (decision NET-036):
                # the files its own gate names, not the whole directory.
                set --
                for file in $(sed -n 's/^files="\(.*\)"$/\1/p' \
                    "$root/tarwin-net/check-kernel-profile.sh"); do
                    set -- "$@" "$root/$path/$file.swift"
                done
                [ $# -gt 0 ] || {
                    echo "build.sh: tarwin-net names no kernel-profile files" >&2; exit 1; } ;;
            TarwinProbeVerified)
                # Authentication, machine adaptation and metered-hit integration
                # are dependency-closed in these files. The rest of the verified
                # package composes kernel boot/train storage not needed by the
                # guest's signed native-probe evidence.
                set -- \
                    "$root/$path/Blake3.swift" \
                    "$root/$path/Verification.swift" \
                    "$root/$path/StorageLayout.swift" \
                    "$root/$path/TrapRepair.swift" \
                    "$root/$path/CanonicalImage.swift" \
                    "$root/$path/Admission.swift" \
                    "$root/$path/Sandbox.swift" \
                    "$root/$path/Machine.swift" \
                    "$root/$path/Integration.swift" ;;
            VirtioGuest|VirtioBlockService)
                # Two modules of one package: `package` declarations cross.
                packageflags="-package-name virtio" ;;
        esac
        # A kernel module must compile without implicit allocation; the
        # freestanding compile gate (check-embedded.sh) fails a module that
        # does not. Here such a module is named and compiled over the guest's
        # heap, so one package's defect does not stop every other package's
        # cases from running on target.
        # shellcheck disable=SC2086
        if ! compile -O -no-allocations $packageflags -module-name "$module" -emit-module \
            -emit-module-path "$built" "$@" 2> "$dir/$module.strict.log"; then
            cat "$dir/$module.strict.log" >&2
            # shellcheck disable=SC2086
            compile -O $packageflags -module-name "$module" -emit-module \
                -emit-module-path "$built" "$@"
            : > "$dir/$module.allocates"
            allocating="$allocating $arch:$module"
        fi
    done
    # The memory routines are byte loops; loop-idiom recognition would turn
    # each into a call to itself.
    compile -O -Xllvm -disable-loop-idiom-all -module-name GuestRuntime -emit-module \
        -emit-module-path "$dir/GuestRuntime.swiftmodule" \
        -c "$here"/Sources/GuestRuntime/*.swift -o "$dir/GuestRuntime.o"
    for module in GuestPlatform GuestSuite; do
        compile -O -module-name "$module" -emit-module \
            -emit-module-path "$dir/$module.swiftmodule" "$here/Sources/$module"/*.swift
    done
    # The System calls cases name every call of the train by the kernel's own
    # generated table, so the image holds no copy of it that could drift.
    {
        printf 'let guestCallTable: [(number: UInt64, symbol: StaticString)] = [\n'
        sed -n 's/^ *public static let \([A-Za-z0-9]*\): UInt64 = \([0-9]*\)$/  (\2, "\1"),/p' \
            "$root/tarwin-syscall/Sources/TarwinSyscall/CallNumbers.swift"
        printf ']\n'
    } > "$dir/CallTable.swift"
    compile -O -module-name GuestCases -emit-module \
        -emit-module-path "$dir/GuestCases.swiftmodule" "$here"/Sources/GuestCases/*.swift \
        "$here"/../Sources/LimitSearch/*.swift "$dir/CallTable.swift"
    printf 'public let guestBuild: StaticString = "%s"\n' "$build" > "$dir/Build.swift"
    compile -O -module-name GuestMain -c "$here"/Sources/GuestMain/*.swift "$dir/Build.swift" \
        -o "$dir/GuestMain.o"
    # shellcheck disable=SC2086
    tarwin_conformance_compile "$clang" -target "$target" $asmflags -c "$here/boot/$arch.S" -o "$dir/boot.o"
    arch_loader_fixture="$dir/loader-fixture"
    mkdir -p "$arch_loader_fixture"
    if [ "$arch" = aarch64 ]; then
        cp "$loader_fixture/loader-image.elf" "$loader_fixture/loader-root.der" \
            "$arch_loader_fixture/"
    else
        "$probe_fixture_tool" "$arch" "$arch_loader_fixture/loader-image.elf" \
            "$arch_loader_fixture/loader-root.der" >&2
    fi
    # shellcheck disable=SC2086
    tarwin_conformance_compile "$clang" -target "$target" $asmflags -I "$arch_loader_fixture" \
        -c "$here/boot/loader-fixture.S" -o "$dir/loader-fixture.o"
    probe_image tally scheduler "$here/probes/tally.swift" \
        --map array:64:8 --map percpu:8:8 --map hash:64:24 --map ring:64:24
    probe_image guard packet "$here/probes/guard.swift" --map array:4:8 --map percpu:4:8
    probe_image route packet "$here/probes/route.swift"
    probe_image deliver endpoint "$here/probes/deliver.swift" --map hash:8:24 --map percpu:4:8
    probe_image trivial tracepoint "$here/probes/trivial.swift"
    probe_image wide scheduler "$here/probes/wide.swift" \
        --map ring:64:9 --map ring:64:256
    signed_probe_image
    record_image tracepoint tracepoint 5
    record_image entry entry 7
    record_image exit exit 8
    record_image scheduler scheduler 5
    record_image sysenter sys-enter 7
    record_image sysexit sys-exit 11
    record_image block block 7
    record_image file file-event 6
    record_image audit audit 5
    # shellcheck disable=SC2086
    tarwin_conformance_compile "$clang" -target "$target" $asmflags -I "$dir" \
        -c "$here/boot/probe-fixture.S" -o "$dir/probe-fixture.o"
    # shellcheck disable=SC2086
    tarwin_conformance_compile "$clang" -target "$target" $asmflags -I "$dir" \
        -c "$here/boot/signed-probe-fixture.S" -o "$dir/signed-probe-fixture.o"
    # shellcheck disable=SC2086
    tarwin_conformance_compile "$clang" -target "$target" $asmflags \
        -c "$root/tarwin-probe/Sources/TarwinProbeEntryAsm/Enter.S" -o "$dir/probe-enter.o"
    # shellcheck disable=SC2086
    tarwin_conformance_compile "$clang" -target "$target" $asmflags \
        -c "$here/boot/debug-stop.S" -o "$dir/debug-stop.o"
    # The Storage cases: the NIST XTS vectors TRFS's external-reference
    # tests hold, and the AES-instruction routines of this architecture
    # (the other two files assemble to nothing).
    # shellcheck disable=SC2086
    tarwin_conformance_compile "$clang" -target "$target" $asmflags \
        -I "$root/trfs/external-reference/vectors" \
        -c "$here/boot/storage-fixture.S" -o "$dir/storage-fixture.o"
    for aes in X64 Aarch64 Rv64; do
        # shellcheck disable=SC2086
        tarwin_conformance_compile "$clang" -target "$target" $asmflags \
            -c "$root/trfs/Sources/TRFSAesAsm/$aes.S" -o "$dir/trfs-aes-$aes.o"
    done
    tarwin_conformance_compile "$lld" -T "$here/boot/$arch.ld" --gc-sections -z max-page-size=4096 \
        -o "$dir/guest.elf" "$dir/boot.o" "$dir/loader-fixture.o" "$dir/probe-fixture.o" \
        "$dir/signed-probe-fixture.o" "$dir/probe-enter.o" "$dir/debug-stop.o" "$dir/storage-fixture.o" \
        "$dir/trfs-aes-X64.o" "$dir/trfs-aes-Aarch64.o" "$dir/trfs-aes-Rv64.o" \
        "$dir/GuestMain.o" "$dir/GuestRuntime.o"
    # Publish atomically: the adapter hashes the image before and after a run.
    cp "$dir/guest.elf" "$images/.$build.$arch.elf.tmp"
    mv "$images/.$build.$arch.elf.tmp" "$images/$build.$arch.elf"
    echo "conformance guest: $images/$build.$arch.elf"
done
if [ -n "$allocating" ]; then
    echo "conformance guest: NOT allocation-free, compiled over the guest heap:$allocating" >&2
fi
