#!/bin/sh
# Compile the freestanding components, including the actual shared call table.
# This does not link a kernel, run a guest, or establish physical conformance.
# Every module is attempted even when an earlier one failed, so one package's
# regression cannot hide the state of the rest; the exit status stays nonzero
# until every module compiles for every target.
set -u
root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT
compiler=${SWIFTC:-}
if [ -n "$compiler" ]; then
    case $compiler in
        */*) [ -x "$compiler" ] || compiler= ;;
        *) compiler=$(command -v -- "$compiler" 2>/dev/null || true) ;;
    esac
else
    compiler=$(command -v swiftc 2>/dev/null || true)
fi
nicecmd=$(command -v nice 2>/dev/null || true)
if [ -z "$nicecmd" ]; then
    echo "nice is required for shared build machines" >&2
    exit 2
fi
if [ -z "$compiler" ]; then
    echo "swiftc is required for the freestanding compile gate" >&2
    exit 2
fi
compile() {
    "$nicecmd" -n 10 "$compiler" "$@"
}
failures=
for target in aarch64-none-none-elf x86_64-unknown-none-elf riscv64-none-none-eabi; do
    dir="$out/$target"
    targetfailures=
    mkdir "$dir"
    # RawLayout and the Builtin module are what the kernel packages already
    # require in their SwiftPM manifests; the freestanding compile must use the
    # same feature gates or it measures a different language than the host build.
    set -- -target "$target" -wmo -O -no-allocations -parse-as-library -enable-experimental-feature Embedded -enable-experimental-feature Extern -enable-experimental-feature RawLayout -enable-builtin-module
    case $target in
        aarch64-*) archpath=tarwin-arch-aarch64/Sources/TarwinArchAarch64 ;;
        x86_64-*) archpath=tarwin-arch-x64/Sources/TarwinArchX64 ;;
        riscv64-*) archpath=tarwin-arch-rv64/Sources/TarwinArchRv64 ;;
        *) echo "unknown target $target" >&2; exit 2 ;;
    esac
    for module in TarwinABI TarwinSyscall; do
        echo "COMPILE $target:$module"
        if ! compile "$@" -I "$dir" -module-name "$module" -emit-module -emit-module-path "$dir/$module.swiftmodule" \
            "$root/tarwin-syscall/Sources/$module"/*.swift; then
            failures="$failures $target:$module"
            targetfailures="$targetfailures $module"
        fi
    done
    # Dependency order: a module compiles only after the modules it imports.
    # A failing dependency leaves the dependent unverifiable for this target,
    # which the log shows as the cascade it is.
    for path in \
        kcore/Sources/KCore $archpath \
        tarwin-time/Sources/TarwinTime tarwin-sched/Sources/TarwinSched \
        tarwin-object/Sources/TarwinObject tarwin-sync/Sources/TarwinSync \
        tarwin-sync/Sources/TarwinSyncObjects tarwin-mm/Sources/TarwinMM \
        tarwin-boot/Sources/TarwinBoot ../tessera/build/tarwin/Sources/TarwinBootstrap \
        tarwin-security/Sources/TarwinSecurity tarwin-loader/Sources/TarwinLoader \
        tarwin-task/Sources/TarwinTaskCore \
        tarwin-ipc/Sources/TarwinIPC tarwin-ipc/Sources/TarwinIPCChannels \
        tarwin-ipc/Sources/TarwinIPCObservers \
        tarwin-hv/Sources/TarwinHV tarwin-hv/Sources/TarwinHVCalls \
        tarwin-probe/Sources/TarwinProbe tarwin-trace/Sources/TarwinTrace \
        tarwin-trace/debug-image/Sources/TarwinDebugImage \
        tarwin-device/Sources/TarwinIoCompletion tarwin-device/Sources/TarwinDevice \
        tarwin-block/Sources/TarwinBlockWire tarwin-block/Sources/TarwinBlock \
        tarwin-net/Sources/TarwinNetWire tarwin-net/Sources/TarwinNet \
        tarwin-gpu/Sources/TarwinGPU tarwin-power/Sources/TarwinPower \
        trfs/Sources/TarwinFsWire trfs/Sources/TRFS; do
        module=${path##*/}
        echo "COMPILE $target:$module"
        if ! compile "$@" -module-name "$module" -I "$dir" -emit-module -emit-module-path "$dir/$module.swiftmodule" \
            -c "$root/$path"/*.swift -o "$dir/$module.o"; then
            failures="$failures $target:$module"
            targetfailures="$targetfailures $module"
        fi
    done
    echo "COMPILE $target:RegisterCallCheck"
    if ! compile "$@" -module-name RegisterCallCheck -I "$dir" \
        -c "$root/tarwin-hv/tests/TarwinHVCallTests/RegisterFixture.swift" -o "$dir/RegisterCallCheck.o"; then
        failures="$failures $target:RegisterCallCheck"
        targetfailures="$targetfailures RegisterCallCheck"
    fi
    if [ -z "$targetfailures" ]; then
        echo "Compiled kernel components: $target"
    fi
done
if [ -n "$failures" ]; then
    echo "Freestanding compile FAILED for:$failures" >&2
    exit 1
fi
