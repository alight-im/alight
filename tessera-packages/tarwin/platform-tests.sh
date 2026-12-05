#!/bin/sh
# Machine-code gates, freestanding probes, boot integration and hosted user-mode checks.
set -eu
root=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT

# The checked-in diagnostics are deliberately not executable files. Run each
# through the shell its first line names rather than depending on file modes.
run_script() {
    script=$1
    shift
    first=$(sed -n '1p' "$script")
    case $first in
        *bash*) bash "$script" "$@" ;;
        *) sh "$script" "$@" ;;
    esac && return
    # 77 is the probes' own skip verdict: the host cannot execute the probe
    # (no KVM, a missing accelerator), so it is reported rather than failed.
    if [ $? -eq 77 ]; then
        echo "$script: not run on this host (exit 77)" >&2
        return 0
    fi
    return 1
}

run_script "$root/kcore/tests/check-kernel-profile.sh"
run_script "$root/tarwin-arch-aarch64/tests/check-kernel-profile.sh"
run_script "$root/tarwin-arch-x64/tests/check-kernel-profile.sh"
run_script "$root/tarwin-arch-rv64/tests/check-kernel-profile.sh"
run_script "$root/tarwin-time/tests/check-kernel-profile.sh"
run_script "$root/tarwin-mm/tests/check-kernel-profile.sh"
run_script "$root/tarwin-sched/tests/check-kernel-profile.sh"
run_script "$root/tarwin-sync/tests/check-kernel-profile.sh"
run_script "$root/tarwin-ipc/tests/check-kernel-profile.sh"
run_script "$root/tarwin-object/tests/check-kernel-profile.sh"
run_script "$root/tarwin-syscall/tests/check-kernel-profile.sh"
run_script "$root/tarwin-net/check-kernel-profile.sh"
run_script "$root/tarwin-panic/tests/check-kernel-profile.sh"
run_script "$root/tarwin-panic/faults/check-kernel-profile.sh"
run_script "$root/tarwin-panic/recovery/check-kernel-profile.sh"
run_script "$root/tarwin-device/check-profile.sh"
run_script "$root/tarwin-gpu/check-profile.sh"
run_script "$root/tarwin-hv/check-profile.sh"
run_script "$root/tarwin-arch-aarch64/tests/check-entry-assembly.sh"
run_script "$root/tarwin-arch-x64/tests/check-entry-assembly.sh"
run_script "$root/tarwin-arch-rv64/tests/check-entry-assembly.sh"
run_script "$root/tarwin-arch-x64/tests/check-embedded.sh"
run_script "$root/tarwin-arch-rv64/tests/check-embedded.sh"
run_script "$root/tarwin-arch-aarch64/tests/check-embedded-typecheck.sh"
run_script "$root/tarwin-arch-aarch64/tests/check-stack-depth.sh"
run_script "$root/tarwin-arch-aarch64/tests/MemoryRoutinesProbe/run.sh"
run_script "$root/tarwin-arch-aarch64/tests/PreemptionProbe/run.sh"
run_script "$root/tarwin-arch-aarch64/tests/IPIProbe/run.sh"
run_script "$root/tarwin-arch-aarch64/tests/ShootdownProbe/run.sh"
run_script "$root/tarwin-arch-aarch64/tests/LPIProbe/run.sh"
run_script "$root/tarwin-arch-aarch64/tests/EntropyProbe/run.sh"
run_script "$root/tarwin-arch-aarch64/tests/FirmwareIdleProbe/run.sh"
run_script "$root/tarwin-arch-aarch64/tests/KernelDebugProbe/run.sh"
run_script "$root/tarwin-arch-aarch64/tests/KernelDebugSMPProbe/run.sh"
run_script "$root/tarwin-arch-aarch64/tests/ContextSwitchProbe/run.sh"
run_script "$root/tarwin-arch-aarch64/tests/ControlFlowProbe/run.sh"
run_script "$root/tarwin-arch-aarch64/tests/ExceptionVectorProbe/run.sh"
run_script "$root/tarwin-arch-aarch64/tests/GICInterruptProbe/run.sh"
run_script "$root/tarwin-arch-aarch64/tests/KernelEntryProbe/run.sh"
run_script "$root/tarwin-arch-aarch64/tests/KernelFloatingPointProbe/run.sh"
run_script "$root/tarwin-arch-aarch64/tests/KernelShadowStackProbe/run.sh"
run_script "$root/tarwin-arch-aarch64/tests/LPA2TranslationProbe/run.sh"
run_script "$root/tarwin-arch-aarch64/tests/LiveTranslationProbe/run.sh"
run_script "$root/tarwin-arch-aarch64/tests/MTEProbe/run.sh"
run_script "$root/tarwin-arch-aarch64/tests/SMEStateProbe/run.sh"
run_script "$root/tarwin-arch-aarch64/tests/SVEStateProbe/run.sh"
run_script "$root/tarwin-arch-aarch64/tests/SecondaryEntryProbe/run.sh"
run_script "$root/tarwin-arch-aarch64/tests/SpeculationEntryProbe/run.sh"
run_script "$root/tarwin-arch-aarch64/tests/TLBIRangeProbe/run.sh"
run_script "$root/tarwin-arch-aarch64/tests/UserCopyProbe/run.sh"
run_script "$root/tarwin-arch-rv64/tests/check-stack-depth.sh"
run_script "$root/tarwin-arch-x64/tests/check-stack-depth.sh"
run_script "$root/tarwin-arch-rv64/tests/MemoryRoutinesProbe/run.sh"
run_script "$root/tarwin-arch-rv64/tests/ContextSwitchProbe/run.sh"
run_script "$root/tarwin-arch-rv64/tests/ControlFlowProbe/run.sh"
run_script "$root/tarwin-arch-rv64/tests/GuestEntryProbe/run.sh"
run_script "$root/tarwin-arch-rv64/tests/LiveTranslationProbe/run.sh"
run_script "$root/tarwin-arch-rv64/tests/PreemptionProbe/run.sh"
run_script "$root/tarwin-arch-rv64/tests/IPIProbe/run.sh"
run_script "$root/tarwin-arch-rv64/tests/ShootdownProbe/run.sh"
run_script "$root/tarwin-arch-x64/tests/MemoryRoutinesProbe/run.sh"
run_script "$root/tarwin-arch-x64/tests/GuestEntryProbe/run.sh"
run_script "$root/tarwin-arch-x64/tests/LiveTranslationProbe/run.sh"
run_script "$root/tarwin-arch-x64/tests/PreemptionProbe/run.sh"
run_script "$root/tarwin-arch-x64/tests/IPIProbe/run.sh"
run_script "$root/tarwin-arch-x64/tests/KernelDebugProbe/run.sh"
run_script "$root/tarwin-arch-x64/tests/KernelDebugSMPProbe/run.sh"
run_script "$root/tarwin-arch-rv64/tests/KernelDebugProbe/run.sh"
run_script "$root/tarwin-arch-rv64/tests/KernelDebugSMPProbe/run.sh"
run_script "$root/tarwin-arch-x64/tests/ShootdownProbe/run.sh"
run_script "$root/tarwin-arch-x64/tests/MachineCheckProbe/run.sh"
run_script "$root/tarwin-arch-x64/tests/ContextSwitchProbe/run.sh"
run_script "$root/tarwin-arch-x64/tests/ExceptionVectorProbe/run.sh"
run_script "$root/tarwin-arch-x64/tests/KernelEntryProbe/run.sh"
run_script "$root/tarwin-arch-x64/tests/UserCopyProbe/run.sh"
run_script "$root/tarwin-arch-x64/tests/SyscallEntryProbe/run.sh"
run_script "$root/tarwin-arch-rv64/tests/ExceptionVectorProbe/run.sh"
run_script "$root/tarwin-arch-rv64/tests/KernelEntryProbe/run.sh"
run_script "$root/tarwin-arch-rv64/tests/UserCopyProbe/run.sh"
run_script "$root/tarwin-arch-rv64/tests/UserModeEntryProbe/run.sh"
run_script "$root/tarwin-arch-x64/tests/ControlFlowProbe/run.sh"
run_script "$root/tarwin-arch-x64/tests/FiveLevelPagingProbe/run.sh"
run_script "$root/tarwin-arch-x64/tests/HardwareEntropyProbe/run.sh"
run_script "$root/tarwin-arch-x64/tests/IdleWaitProbe/run.sh"
run_script "$root/tarwin-arch-x64/tests/KernelFloatingPointProbe/run.sh"
run_script "$root/tarwin-arch-x64/tests/MonitorWaitProbe/run.sh"
run_script "$root/tarwin-arch-x64/tests/ProcessorIdentityProbe/run.sh"
run_script "$root/tarwin-arch-x64/tests/SpeculationEntryProbe/run.sh"
run_script "$root/tarwin-arch-rv64/tests/EntropyProbe/run.sh"
run_script "$root/tarwin-arch-rv64/tests/FirmwareIdleProbe/run.sh"
run_script "$root/tarwin-arch-rv64/tests/KernelFloatingPointProbe/run.sh"
run_script "$root/tarwin-arch-rv64/tests/MachineIdentityProbe/run.sh"
run_script "$root/tarwin-arch-rv64/tests/SpeculationEntryProbe/run.sh"

run_script "$root/tarwin-loader/tests/LoaderExecutionProbe/run.sh"
run_script "$root/tarwin-sched/tests/Aarch64SchedulingProbe/run.sh"
run_script "$root/tarwin-sched/tests/Aarch64SMPSchedulingProbe/run.sh"
run_script "$root/tarwin-sched/tests/X64SchedulingProbe/run.sh"
run_script "$root/tarwin-sched/tests/X64SMPSchedulingProbe/run.sh"
run_script "$root/tarwin-sched/tests/Rv64SchedulingProbe/run.sh"
run_script "$root/tarwin-sched/tests/Rv64SMPSchedulingProbe/run.sh"

for pkg in kcore tarboot tarwin-boot tarwin-arch-aarch64 tarwin-arch-x64 tarwin-arch-rv64 tarwin-arch-hosted tarwin-loader tarwin-mm tarwin-time tarwin-sched; do
    swift test --package-path "$root/$pkg" --scratch-path "$out/host-$pkg"
done
swift test --package-path "$root/../tessera/build/tarwin" --scratch-path "$out/host-bootstrap"

# Boot TarwinBoot's measured slot-selection and fallback behavior in the
# three-ISA conformance guest. This is a real boot of the guest image under
# QEMU; it is not a claim that a production kernel image boots yet.
run_script "$root/conformance/check-boot-guest.sh"

# Boot-chain integration: compose the kernel and its probe variants plus the
# signed W0 boot set for every accepted architecture, check their artifact
# facts against the boot ledger and boot the chain under QEMU as far as the
# tree implements it. A boot that stops anywhere but its recorded boundary
# fails here; a chain the tree cannot yet build or boot is the ledger's
# recorded implementation boundary, not a regression. The remaining section 6
# areas — boot-configuration admission, firmware handoff, slot scenarios, the
# soft-reboot and recovery probes and CPU bring-up — are boot-tests.sh's
# default matrix.
run_script "$root/boot-tests.sh" --only=composition,boot-chain

# The hosted composition and sandboxed task preflight are macOS integration
# paths. They boot Tarwind in user mode, exercise its syscall gate and start
# the real tarwin-task executable; they are not native-boot evidence.
if [ "$(uname -s)" = Darwin ]; then
    swift test --package-path "$root/conformance/tarwind-hosted" \
        --scratch-path "$out/host-tarwind-hosted" --filter HostedConformanceTests
    run_script "$root/conformance/hosted-e2e/check.sh"
else
    echo "hosted user-mode Tarwin integration requires macOS; not run on $(uname -s)" >&2
fi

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
    run_script "$root/tarwin-time/tests/ArmDeadlineProbe/run.sh"
    run_script "$root/tarwin-time/tests/ArmClockSMPProbe/run.sh"
    run_script "$root/tarwin-time/tests/X64DeadlineProbe/run.sh"
    run_script "$root/tarwin-time/tests/X64ReferenceTimerProbe/run.sh"
    run_script "$root/tarwin-time/tests/RvDeadlineProbe/run.sh"
    run_script "$root/tarboot/tests/VHEProbe/run.sh"
fi

# tarboot's FirmwareProbe and the x64/rv64 transfer probes are deliberately
# not wired here: they hard-require machine-local firmware images
# (QEMU_FIRMWARE, EDK2_CODE/EDK2_VARS, built edk2 BaseTools) that no
# portable default exists for, so they run where a developer sets that
# environment up rather than in every platform-tests invocation.
