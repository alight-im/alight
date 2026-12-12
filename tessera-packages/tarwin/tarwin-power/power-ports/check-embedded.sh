#!/bin/sh
# Compile TarwinPowerPorts as freestanding Embedded Swift with heap
# allocation disabled, for every Tarwin target, against that target's
# architecture package. The ports are kernel code only, so a hosted build
# compiles their decisions and not the ports; this does, and assembles the
# rv64 firmware calls. It does not link or boot a kernel (the probes under
# `tests/` do that on every architecture: `tests/Rv64PerformanceProbe`
# boots the rv64 CPPC performance boundary, `tests/Aarch64PerformanceProbe`
# boots the memory-mapped performance port, `tests/X64PerformanceProbe`
# boots the x64 model-specific-register port and
# `tests/Aarch64SystemPowerProbe` boots the PSCI terminal-power boundary and
# `tests/Rv64SystemPowerProbe` boots the SBI terminal-power boundary and
# `tests/X64SystemPowerProbe` boots the ACPI terminal-power boundary and
# exercises the legacy and hardware-reduced sleeping-state ports and the
# runtime fixed-event port in passive memory and the hardware-reduced port
# through serial-port scratch registers).
set -eu

here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
. "$here/../swiftq.sh"
root=$(CDPATH= cd -- "$here/../.." && pwd)
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT HUP INT TERM
compiler=${SWIFTC:-swiftc}

compile_module() {
    module=$1
    path=$2
    shift 2
    tarwin_power_swiftq "$compiler" \
        -target "$target" -wmo -O -no-allocations -parse-as-library \
        -enable-experimental-feature Embedded \
        -enable-experimental-feature Extern \
        -enable-experimental-feature RawLayout \
        -enable-builtin-module "$@" \
        -I "$dir" -module-name "$module" \
        -emit-module -emit-module-path "$dir/$module.swiftmodule" \
        -c "$root/$path"/*.swift -o "$dir/$module.o" 2>"$dir/$module.log" \
        || { cat "$dir/$module.log" >&2; exit 1; }
}

for target in aarch64-none-none-elf x86_64-unknown-none-elf riscv64-none-none-eabi; do
    dir="$out/$target"
    mkdir "$dir"
    compile_module KCore kcore/Sources/KCore
    compile_module TarwinTime tarwin-time/Sources/TarwinTime
    compile_module TarwinSched tarwin-sched/Sources/TarwinSched
    compile_module TarwinPower tarwin-power/Sources/TarwinPower
    case $target in
        aarch64-*)
            port="ArmIdlePort ArmSystemPowerPort"
            compile_module TarwinArchAarch64 tarwin-arch-aarch64/Sources/TarwinArchAarch64 ;;
        x86_64-*)
            port="X64IdlePort X64HaltIdlePort X64PerformancePort X64SystemPowerPort X64ACPIHardwareReducedSleepPort X64ACPILegacySleepPort X64ACPIFixedEventPort"
            compile_module TarwinArchX64 tarwin-arch-x64/Sources/TarwinArchX64 ;;
        riscv64-*)
            port="RvIdlePort RvPerformancePort RvSystemPowerPort"
            tarwin_power_swiftq clang --target=riscv64-unknown-elf -march=rv64gc -ffreestanding -c \
                "$root/tarwin-power/power-ports/Sources/TarwinPowerPortsRv64Asm/Performance.S" \
                -o "$dir/Performance.o"
            for routine in tarwin_power_rv64_cppc_probe tarwin_power_rv64_cppc_write; do
                if ! llvm-nm --defined-only --extern-only "$dir/Performance.o" | grep -qw "$routine"; then
                    echo "Performance.S ($target) does not define $routine" >&2
                    exit 1
                fi
            done
            compile_module TarwinArchRv64 tarwin-arch-rv64/Sources/TarwinArchRv64 ;;
    esac
    compile_module TarwinPowerPorts tarwin-power/power-ports/Sources/TarwinPowerPorts \
        -strict-memory-safety
    if grep -F 'StrictMemorySafety' "$dir/TarwinPowerPorts.log" >/dev/null; then
        cat "$dir/TarwinPowerPorts.log" >&2
        echo "TarwinPowerPorts ($target) has unsafe constructs not marked \`unsafe\`" >&2
        exit 1
    fi
    # The port itself is compiled only for its own target; make sure it was.
    for name in $port; do
        if ! strings "$dir/TarwinPowerPorts.swiftmodule" | grep -q "$name"; then
            echo "TarwinPowerPorts ($target) has no $name" >&2
            exit 1
        fi
    done
    echo "Compiled TarwinPowerPorts with $port: $target"
done
