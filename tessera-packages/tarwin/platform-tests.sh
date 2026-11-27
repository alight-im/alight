#!/bin/sh
# This checks Swift machine code, not KLF kernel-profile TIR or a bootable image.
set -eu
root=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT
"$root/kcore/tests/check-kernel-profile.sh"
"$root/tarwin-arch-aarch64/tests/check-kernel-profile.sh"
"$root/tarwin-arch-x64/tests/check-kernel-profile.sh"
"$root/tarwin-arch-rv64/tests/check-kernel-profile.sh"
"$root/tarwin-time/tests/check-kernel-profile.sh"
"$root/tarwin-sched/tests/check-kernel-profile.sh"
"$root/tarwin-arch-aarch64/tests/check-entry-assembly.sh"
"$root/tarwin-arch-x64/tests/check-entry-assembly.sh"
"$root/tarwin-arch-rv64/tests/check-entry-assembly.sh"
"$root/tarwin-arch-x64/tests/check-embedded.sh"
"$root/tarwin-arch-rv64/tests/check-embedded.sh"
"$root/tarwin-arch-aarch64/tests/check-stack-depth.sh"
"$root/tarwin-arch-aarch64/tests/MemoryRoutinesProbe/run.sh"
"$root/tarwin-arch-aarch64/tests/PreemptionProbe/run.sh"
"$root/tarwin-arch-aarch64/tests/IPIProbe/run.sh"
"$root/tarwin-arch-aarch64/tests/ShootdownProbe/run.sh"
"$root/tarwin-arch-aarch64/tests/LPIProbe/run.sh"
"$root/tarwin-arch-aarch64/tests/EntropyProbe/run.sh"
"$root/tarwin-arch-aarch64/tests/FirmwareIdleProbe/run.sh"
"$root/tarwin-arch-aarch64/tests/KernelDebugProbe/run.sh"
"$root/tarwin-arch-aarch64/tests/KernelDebugSMPProbe/run.sh"
"$root/tarwin-arch-rv64/tests/check-stack-depth.sh"
"$root/tarwin-arch-x64/tests/check-stack-depth.sh"
"$root/tarwin-arch-rv64/tests/MemoryRoutinesProbe/run.sh"
"$root/tarwin-arch-rv64/tests/ContextSwitchProbe/run.sh"
"$root/tarwin-arch-rv64/tests/ControlFlowProbe/run.sh"
"$root/tarwin-arch-rv64/tests/GuestEntryProbe/run.sh"
"$root/tarwin-arch-rv64/tests/LiveTranslationProbe/run.sh"
"$root/tarwin-arch-rv64/tests/PreemptionProbe/run.sh"
"$root/tarwin-arch-rv64/tests/IPIProbe/run.sh"
"$root/tarwin-arch-rv64/tests/ShootdownProbe/run.sh"
"$root/tarwin-arch-x64/tests/MemoryRoutinesProbe/run.sh"
"$root/tarwin-arch-x64/tests/GuestEntryProbe/run.sh"
"$root/tarwin-arch-x64/tests/LiveTranslationProbe/run.sh"
"$root/tarwin-arch-x64/tests/PreemptionProbe/run.sh"
"$root/tarwin-arch-x64/tests/IPIProbe/run.sh"
"$root/tarwin-arch-x64/tests/KernelDebugProbe/run.sh"
"$root/tarwin-arch-x64/tests/KernelDebugSMPProbe/run.sh"
"$root/tarwin-arch-rv64/tests/KernelDebugProbe/run.sh"
"$root/tarwin-arch-rv64/tests/KernelDebugSMPProbe/run.sh"
"$root/tarwin-arch-x64/tests/ShootdownProbe/run.sh"
"$root/tarwin-arch-x64/tests/MachineCheckProbe/run.sh"
"$root/tarwin-arch-x64/tests/ContextSwitchProbe/run.sh"
"$root/tarwin-arch-x64/tests/ExceptionVectorProbe/run.sh"
"$root/tarwin-arch-x64/tests/KernelEntryProbe/run.sh"
"$root/tarwin-arch-x64/tests/UserCopyProbe/run.sh"
"$root/tarwin-arch-rv64/tests/ExceptionVectorProbe/run.sh"
"$root/tarwin-arch-rv64/tests/KernelEntryProbe/run.sh"
"$root/tarwin-arch-rv64/tests/UserCopyProbe/run.sh"
"$root/tarwin-arch-x64/tests/ControlFlowProbe/run.sh"
"$root/tarwin-arch-x64/tests/FiveLevelPagingProbe/run.sh"
"$root/tarwin-arch-x64/tests/HardwareEntropyProbe/run.sh"
"$root/tarwin-arch-x64/tests/IdleWaitProbe/run.sh"
"$root/tarwin-arch-x64/tests/KernelFloatingPointProbe/run.sh"
"$root/tarwin-arch-x64/tests/MonitorWaitProbe/run.sh"
"$root/tarwin-arch-x64/tests/ProcessorIdentityProbe/run.sh"
"$root/tarwin-arch-x64/tests/SpeculationEntryProbe/run.sh"
"$root/tarwin-arch-rv64/tests/EntropyProbe/run.sh"
"$root/tarwin-arch-rv64/tests/FirmwareIdleProbe/run.sh"
"$root/tarwin-arch-rv64/tests/KernelFloatingPointProbe/run.sh"
"$root/tarwin-arch-rv64/tests/MachineIdentityProbe/run.sh"
"$root/tarwin-arch-rv64/tests/SpeculationEntryProbe/run.sh"
for pkg in kcore tarboot tarwin-boot tarwin-arch-aarch64 tarwin-arch-x64 tarwin-arch-rv64 tarwin-mm tarwin-time tarwin-sched; do
    swift test --package-path "$root/$pkg" --scratch-path "$out/host-$pkg"
done
swift test --package-path "$root/../tessera/build/tarwin" --scratch-path "$out/host-bootstrap"

if [ -n "${EMBEDDED_SWIFTC:-}" ]; then
    composition="$root/../tessera/build/tarwin"
    bin=$(CDPATH= cd -- "$(dirname -- "$EMBEDDED_SWIFTC")" && pwd)
    for target in aarch64-none-none-elf x86_64-unknown-none-elf riscv64-none-none-eabi; do
        dest="$out/$target"
        mkdir "$dest"
        # Resolve the W1 dependency graph in regular Embedded mode. Some
        # higher-level device registries allocate; the checked roots below cannot.
        set -- --package-path "$composition" --scratch-path "$dest/build" \
            --triple "$target" --toolchain "$bin/.." -c release
        "$bin/swift" build "$@" --target TarwinW1Bootstrap -Xswiftc -wmo \
            -Xswiftc -enable-experimental-feature -Xswiftc Embedded \
            -Xswiftc -enable-experimental-feature -Xswiftc Extern \
            -Xswiftc -enable-experimental-feature -Xswiftc Volatile
        modules=$("$bin/swift" build "$@" --show-bin-path)/Modules
        for src in "$root/kcore/Sources/KCore" "$root/tarwin-boot/Sources/TarwinBoot" \
            "$root/tarboot/Sources/Tarboot" "$root/tarwin-arch-aarch64/Sources/TarwinArchAarch64" \
            "$root/tarwin-arch-x64/Sources/TarwinArchX64" "$root/tarwin-arch-rv64/Sources/TarwinArchRv64" \
            "$root/tarwin-mm/Sources/TarwinMM" "$root/tarwin-time/Sources/TarwinTime" \
            "$root/tarwin-sched/Sources/TarwinSched" "$root/tarwin-loader/Sources/TarwinLoader" \
            "$composition"/Sources/*; do
            module=$(basename "$src")
            "$bin/swiftc" -target "$target" -enable-experimental-feature Embedded \
                -enable-experimental-feature Extern -enable-experimental-feature Volatile \
                -enable-experimental-feature RawLayout \
                -no-allocations -wmo -Osize -parse-as-library -module-name "$module" \
                -I "$modules" -emit-object -o "$dest/$module.o" "$src"/*.swift
        done
        echo "$target: built W1 in Embedded mode; separately compiled platform and composition source roots without allocations"
    done
fi
