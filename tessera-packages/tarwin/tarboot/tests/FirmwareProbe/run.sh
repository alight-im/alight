#!/bin/bash
# Test images only. See README.md for the required toolchains and firmware.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/../../.." && pwd)
. "$here/../../swiftq.sh"
bin=$(dirname "${EMBEDDED_SWIFTC:?set EMBEDDED_SWIFTC to the swift.org toolchain swiftc}")
fw=${QEMU_FIRMWARE:?set QEMU_FIRMWARE to the QEMU firmware data directory}
out=$(mktemp -d)
if [[ ${TARBOOT_PROBE_KEEP_SCRATCH:-0} == 1 ]]; then
    trap 'echo "tarboot firmware scratch: $out" >&2' EXIT
else
    trap 'rm -rf "$out"' EXIT
fi
composition="$root/../tessera/build/tarwin"
if [[ ${TARBOOT_ENTER_W1_INTAKE:-0} != 1 ]]; then
    tarboot_swiftq swiftc "$composition/Tests/TarbootPreflightTests/Fixture.swift" "$here/HostSHA256.swift" "$here/WriteFixture.swift" -o "$out/write-fixture"
fi
tarboot_swiftq swiftc "$here/HostSHA256.swift" "$here/RunFirmware.swift" -o "$out/run-firmware"
for isa in "${@:-all}"; do
    if [[ $isa == all ]]; then targets=(aarch64 x86_64 riscv64); else targets=("$isa"); fi
    for arch in "${targets[@]}"; do
        case $arch in
            aarch64) triple=aarch64-none-none-elf; suffix=AA64; vars=arm;;
            x86_64) triple=x86_64-unknown-none-elf; suffix=X64; vars=i386;;
            riscv64) triple=riscv64-none-none-eabi; suffix=RISCV64; vars=riscv;;
            *) echo "unknown firmware target: $arch" >&2; exit 2;;
        esac
        d="$out/$arch"
        mkdir -p "$d/esp/EFI/BOOT"
        image="$d/esp/EFI/BOOT/BOOT$suffix.EFI"
        flags=(-target "$triple" -enable-experimental-feature Embedded -enable-experimental-feature RawLayout -enable-builtin-module -no-allocations -wmo -O
               -Xfrontend -disable-stack-protector -parse-as-library -I "$d")
        if [[ $arch == x86_64 ]]; then flags+=(-D TARBOOT_EFI_PE_COFF); fi
        extra=()
        pe_flags=()
        if [[ $arch == aarch64 ]]; then
            tarboot_swiftq "$bin/clang" -target aarch64-unknown-windows-msvc -c "$here/ChkstkAArch64.S" -o "$d/chkstk.obj"
            extra+=("$d/chkstk.obj")
        elif [[ $arch == x86_64 ]]; then
            tarboot_swiftq "$bin/clang" -target x86_64-unknown-windows-msvc -c "$here/ChkstkX64.S" -o "$d/chkstk.obj"
            extra+=("$d/chkstk.obj")
        fi
        if [[ ${TARBOOT_TEST_CPU:-0} != 0 ]]; then
            flags+=(-D TARBOOT_TEST_CPU -enable-experimental-feature Extern)
            if [[ ${TARBOOT_TEST_CPU:-0} == refusal ]]; then
                [[ $arch == aarch64 ]] || exit 2
                flags+=(-D TARBOOT_TEST_CPU_REFUSAL)
            fi
            tarboot_swiftq swift "$composition-stage0/ProcessorVariants.swift" "$arch" > "$d/processor.ll"
            if [[ $arch == riscv64 ]]; then machine="$triple"; else machine="$arch-unknown-windows-msvc"; fi
            tarboot_swiftq "$bin/clang" -target "$machine" -O2 -Wno-override-module -c "$d/processor.ll" -o "$d/processor.o"
            extra+=("$d/processor.o")
        fi
        if [[ ${TARBOOT_TEST_TSC_REFUSAL:-0} == 1 ]]; then
            [[ $arch == x86_64 && ${TARBOOT_TEST_CPU:-0} == 1 ]] || exit 2
            flags+=(-D TARBOOT_TEST_TSC_REFUSAL)
            tarboot_swiftq swift "$root/tarwin-time/tools/X64Timer.swift" > "$d/tsc.ll"
            tarboot_swiftq "$bin/clang" -target x86_64-unknown-windows-msvc -Wno-override-module -O2 -c "$d/tsc.ll" -o "$d/tsc.obj"
            extra+=("$d/tsc.obj")
        fi
        if [[ -n ${TARBOOT_TEST_STAGE0_ARCHIVE:-} ]]; then
            [[ $arch == aarch64 || ($arch == x86_64 && ${TARBOOT_TEST_CPU:-0} == x64-refusal && -n ${TARBOOT_TEST_SIGNATURE:-}) ]] || exit 2
            flags+=(-D TARBOOT_TEST_STAGE0)
        fi
        modules=()
        if [[ ${TARBOOT_TEST_BOOT_HART:-0} == 1 ]]; then
            [[ $arch == riscv64 && ${TARBOOT_TEST_SMP_TABLES:-0} == 1 ]] || exit 2
            flags+=(-D TARBOOT_TEST_BOOT_HART -enable-experimental-feature Extern)
            modules+=("$root/tarwin-arch-rv64/Sources/TarwinArchRv64")
            tarboot_swiftq swift "$root/tarwin-arch-rv64/tools/HSM.swift" > "$d/hsm.S"
            tarboot_swiftq "$bin/clang" -target "$triple" -mno-relax -c "$d/hsm.S" -o "$d/hsm.o"
            extra+=("$d/hsm.o")
        fi
        entry_source=("$here/CompressedPages.swift")
        if [[ ${TARBOOT_TEST_FIXED_GENID:-0} == 1 ]]; then
            [[ $arch == aarch64 && ${TARBOOT_TEST_RNG:-0} == 1 && ${TARBOOT_TEST_FIFO:-0} == ${TARBOOT_TEST_FIXED_RNG:-0} &&
               ${TARBOOT_TEST_GENERATION:-0} == 0 && ${TARBOOT_TEST_RESTORE:-0} == 0 &&
               -z ${TARBOOT_TEST_SIGNATURE:-} ]] || exit 2
            export TARBOOT_FIXED_BINARY
            TARBOOT_FIXED_BINARY=$(command -v qemu-system-aarch64)
            [[ $TARBOOT_FIXED_BINARY == /* ]] || exit 2
            tarboot_swiftq swift "$here/NoMigrationCheck.swift" "$TARBOOT_FIXED_BINARY" "$d"
            flags+=(-D TARBOOT_TEST_FIXED_GENID -enable-experimental-feature Extern)
            entry_source+=("$here/FixedProbe.swift")
            if [[ ${TARBOOT_TEST_FIXED_RNG:-0} == 0 ]]; then
                tarboot_swiftq swift "$composition-stage0/ArmFIFOAccess.swift" > "$d/fixed.ll"
                tarboot_swiftq "$bin/clang" -target aarch64-unknown-windows-msvc -Wno-override-module -O2 -c "$d/fixed.ll" -o "$d/fixed.obj"
                extra+=("$d/fixed.obj")
            fi
        fi
        if [[ ${TARBOOT_TEST_FIXED_RNG:-0} == 1 ]]; then
            [[ ${TARBOOT_TEST_FIXED_GENID:-0} == 1 && ${TARBOOT_TEST_FIFO:-0} == 1 ]] || exit 2
            flags+=(-D TARBOOT_TEST_FIXED_RNG -D TARWIN_NON_RESTORABLE_DEBUG)
            modules+=("$root/tarwin-security/random/Sources/TarwinRandomCore"
                      "$root/tarwin-security/random/Sources/TarwinKernelRandom")
        fi
        if [[ ${TARBOOT_TEST_Q35_GENID:-0} != 0 ]]; then
            [[ $arch == x86_64 && ${TARBOOT_TEST_MCA:-0} == 0 ]] || exit 2
            flags+=(-D TARBOOT_TEST_Q35_GENID -enable-experimental-feature Extern)
            entry_source+=("$here/Q35Generation.swift")
            tarboot_swiftq swift "$here/Q35Access.swift" > "$d/q35.ll"
            tarboot_swiftq "$bin/clang" -target x86_64-unknown-windows-msvc -Wno-override-module -O2 -c "$d/q35.ll" -o "$d/q35.obj"
            extra+=("$d/q35.obj")
        fi
        if [[ ${TARBOOT_TEST_MCA:-0} != 0 ]]; then
            [[ $arch == x86_64 && ${TARBOOT_TEST_SMP_TABLES:-0} == 0 && -z ${TARBOOT_TEST_SIGNATURE:-} ]] || exit 2
            flags+=(-D TARBOOT_TEST_MCA -enable-experimental-feature Extern)
            if [[ $TARBOOT_TEST_MCA == wide ]]; then flags+=(-D TARBOOT_TEST_MCA_WIDE); fi
            entry_source+=("$here/MCAPages.swift")
            tarboot_swiftq swift "$here/MCAInstructions.swift" > "$d/mca.ll"
            tarboot_swiftq "$bin/clang" -target x86_64-unknown-windows-msvc -Wno-override-module -O2 -c "$d/mca.ll" -o "$d/mca.obj"
            extra+=("$d/mca.obj")
        fi
        if [[ ${TARBOOT_TEST_RO_GENID:-0} == 1 ]]; then
            [[ $arch == aarch64 && ${TARBOOT_TEST_GENERATION:-0} == 1 ]] || exit 2
            flags+=(-D TARBOOT_TEST_RO_GENID)
        fi
        if [[ ${TARBOOT_TEST_FIFO:-0} == 1 ]]; then
            [[ $arch == aarch64 && ${TARBOOT_TEST_TPM:-0} == 1 && ${TARBOOT_TEST_SMP_TABLES:-0} == 0 && -z ${TARBOOT_TEST_SIGNATURE:-} ]] || exit 2
            flags+=(-D TARBOOT_TEST_FIFO -enable-experimental-feature Extern)
            entry_source+=("$here/FIFOProbe.swift")
            tarboot_swiftq swift "$composition-stage0/ArmFIFOAccess.swift" > "$d/fifo.ll"
            tarboot_swiftq "$bin/clang" -target aarch64-unknown-windows-msvc -O2 -Wno-override-module -c "$d/fifo.ll" -o "$d/fifo.obj"
            extra+=("$d/fifo.obj")
        fi
        if [[ ${TARBOOT_TEST_GENERATION:-0} == 1 ]]; then
            [[ ${TARBOOT_TEST_FIFO:-0} == 1 && ${TARBOOT_TEST_RNG:-0} == 1 ]] || exit 2
            flags+=(-D TARBOOT_TEST_GENERATION)
            if [[ ${TARBOOT_TEST_RESTORE:-0} == 1 ]]; then
                flags+=(-D TARBOOT_TEST_RESTORE)
                qemu-img create -q -f qcow2 "$d/state.qcow2" 16M
            fi
            modules+=("$root/tarwin-security/random/Sources/TarwinRandomCore"
                      "$root/tarwin-security/random/Sources/TarwinKernelRandom"
                      "$composition/Sources/TarwinW1Generation")
            if [[ ${TARBOOT_TEST_RESTORE:-0} == 1 ]]; then
                flags+=(-enable-experimental-feature Volatile)
                modules+=("$root/tarwin-object/Sources/TarwinObject"
                          "$root/tarwin-security/random/Sources/TarwinProcessKeys")
                entry_source+=("$here/RestoredKeys.swift")
            fi
        fi
        if [[ ${TARBOOT_TEST_W1_EVIDENCE:-0} == 1 ]]; then
            [[ (${TARBOOT_TEST_GENERATION:-0} == 1 ||
                (${TARBOOT_TEST_FIXED_RNG:-0} == 1 && ${TARBOOT_TEST_COLD_FENCE:-0} == 1)) &&
                ${TARBOOT_ENTER_W0:-0} == 0 ]] || exit 2
            modules+=("$root/tarwin-loader/w0/Sources/TarwinW0Verify")
            flags+=(-D TARBOOT_TEST_W1_EVIDENCE)
            entry_source+=("$composition/Sources/TarwinW1Bootstrap/QEMUReverification.swift" "$here/W1EvidenceProbe.swift")
            printf '%s' 'not-a-signature' > "$d/esp/BOOT.SIG"
        fi
        if [[ ${TARBOOT_TEST_COLD_FENCE:-0} == 1 ]]; then
            [[ (${TARBOOT_TEST_RO_GENID:-0} == 1 || ${TARBOOT_TEST_FIXED_RNG:-0} == 1) &&
               ${TARBOOT_TEST_RESTORE:-0} == 0 && ${TARBOOT_TEST_W1_EVIDENCE:-0} == 1 ]] || exit 2
            flags+=(-D TARBOOT_TEST_COLD_FENCE)
            if [[ ${TARBOOT_TEST_HIGH_PCI:-0} != 0 ]]; then flags+=(-D TARBOOT_TEST_HIGH_PCI); fi
            device="$root/tarwin-device/Sources/TarwinDevice"
            tarboot_swiftq "$bin/swiftc" "${flags[@]}" -module-name TarwinDevice -emit-module -emit-module-path "$d/TarwinDevice.swiftmodule" \
                "$device"/{Range,ColdVirtPCI,VirtBootFence}.swift
            entry_source+=("$composition/Sources/TarwinW1Bootstrap/ColdReverification.swift" "$composition/Sources/TarwinW1Bootstrap/ColdBus.swift" "$here/FenceRegisters.swift")
        fi
        if [[ ${TARBOOT_TEST_KERNEL_INTAKE:-0} == 1 ]]; then
            [[ ${TARBOOT_TEST_COLD_FENCE:-0} == 1 && ${TARBOOT_TEST_FIXED_RNG:-0} == 1 &&
               ${TARBOOT_TEST_HIGH_PCI:-0} == 0 ]] || exit 2
            flags+=(-D TARBOOT_TEST_KERNEL_INTAKE)
            entry_source+=("$composition/Sources/TarwinW1Bootstrap/ColdKernelIntake.swift")
        fi
        if [[ ${TARBOOT_ENTER_W1_INTAKE:-0} == 1 ]]; then
            [[ ${TARBOOT_TEST_KERNEL_INTAKE:-0} == 1 && ${TARBOOT_TEST_FLOOR:-0} == 1 &&
               ${TARBOOT_TEST_CPU:-0} == 1 && ${TARBOOT_TEST_EXTRA_PCI:-0} == 0 &&
               -f ${TARBOOT_W1_SIGNATURE:-} && -f ${TARBOOT_TEST_STAGE0_ARCHIVE:-} ]] || exit 2
            flags+=(-D TARBOOT_ENTER_W1_INTAKE)
            pe_flags+=(/timestamp:0)
            entry_source+=("$composition/Sources/TarwinW1Bootstrap/ColdLog.swift")
            export TARBOOT_TEST_W1_GATE_ONLY=${TARBOOT_TEST_W1_GATE_ONLY:-1}
            case $TARBOOT_TEST_W1_GATE_ONLY in
                1) flags+=(-D TARBOOT_TEST_W1_GATE_ONLY);;
                0) ;;
                *) exit 2;;
            esac
            if [[ ${TARBOOT_TEST_W1_CHANGED_COPY:-0} == 1 ]]; then
                [[ ${TARBOOT_TEST_W1_GATE_ONLY:-0} == 1 ]] || exit 2
                flags+=(-D TARBOOT_TEST_W1_CHANGED_COPY)
            fi
            if [[ ${TARBOOT_TEST_W1_CHANGED_ENVELOPE:-0} == 1 ]]; then
                [[ $TARBOOT_TEST_W1_GATE_ONLY == 1 && ${TARBOOT_TEST_W1_CHANGED_COPY:-0} == 0 ]] || exit 2
                flags+=(-D TARBOOT_TEST_W1_CHANGED_ENVELOPE)
            fi
            entry_source+=("$composition-stage0/QEMUEntry.swift" "$composition-stage0/Kernel/W1Authority.swift" "$here/W1IntakeTransfer.swift")
            tarboot_swiftq swift "$composition-stage0/W1PublicInstallation.swift" "${TARBOOT_W1_INSTALL:?}" \
                "${TARBOOT_W1_BOOT_SHA256:?}" "${TARBOOT_W1_SYSTEM_SHA256:?}" > "$d/install.ll"
            tarboot_swiftq swift "$composition-stage0/ArmHandoffVariants.swift" > "$d/transfer.ll"
            for part in install transfer; do
                tarboot_swiftq "$bin/clang" -target aarch64-unknown-windows-msvc -O2 -Wno-override-module -c "$d/$part.ll" -o "$d/$part.obj"
                extra+=("$d/$part.obj")
            done
        fi
        if [[ ${TARBOOT_TEST_PSCI:-0} == 1 ]]; then
            [[ $arch == aarch64 && ${TARBOOT_TEST_CPU:-0} == 1 && ${TARBOOT_TEST_SMP_TABLES:-0} == 1 ]] || exit 2
            flags+=(-D TARBOOT_TEST_PSCI)
            tarboot_swiftq swift "$composition-stage0/ArmAffinityProbe.swift" > "$d/affinity.ll"
            tarboot_swiftq "$bin/clang" -target aarch64-unknown-windows-msvc -Wno-override-module -c "$d/affinity.ll" -o "$d/affinity.obj"
            extra+=("$d/affinity.obj")
        fi
        if [[ ${TARBOOT_TEST_TRANSLATION:-0} == 1 ]]; then
            [[ $arch == aarch64 && ${TARBOOT_TEST_CPU:-0} == 1 && ${TARBOOT_TEST_SMP_TABLES:-0} == 0 && -z ${TARBOOT_TEST_SIGNATURE:-} ]] || exit 2
            flags+=(-D TARBOOT_TEST_TRANSLATION)
            entry_source+=("$here/TranslationProbe.swift")
            tarboot_swiftq swift "$composition-stage0/ArmTranslationProbe.swift" > "$d/translation.ll"
            tarboot_swiftq "$bin/clang" -target aarch64-unknown-windows-msvc -Wno-override-module -c "$d/translation.ll" -o "$d/translation.obj"
            extra+=("$d/translation.obj")
        fi
        if [[ ${TARBOOT_ENTER_W0:-0} == 1 ]]; then
            [[ $arch == aarch64 && -n ${TARBOOT_TEST_SIGNATURE:-} && ${TARBOOT_TEST_RNG:-0} == 1 && ${TARBOOT_TEST_DISPLAY:-0} == 1 && ${TARBOOT_TEST_SMP_TABLES:-0} == 0 && ${TARBOOT_BAD_SIGNATURE:-0} == 0 ]] || exit 2
            flags+=(-D TARBOOT_ENTER_W0)
            entry_source+=("$composition-stage0/QEMUEntry.swift")
            tarboot_swiftq swift "$composition-stage0/ArmHandoffVariants.swift" > "$d/entry.ll"
            tarboot_swiftq "$bin/clang" -target aarch64-unknown-windows-msvc -Wno-override-module -c "$d/entry.ll" -o "$d/entry.obj"
            extra+=("$d/entry.obj")
        fi
        if [[ -n ${TARBOOT_TEST_SIGNATURE:-} ]]; then
            if [[ $arch == x86_64 && ${TARBOOT_TEST_CPU:-0} == x64-refusal ]]; then
                [[ ${TARBOOT_BAD_SIGNATURE:-0} == 0 ]] || exit 2
                flags+=(-D TARBOOT_TEST_X64_REFUSAL)
            else
                [[ $arch == aarch64 && ${TARBOOT_TEST_CPU:-0} == 1 ]] || exit 2
            fi
            [[ ${TARBOOT_TEST_FLOOR:-0} == 1 && -n ${TARBOOT_TEST_STAGE0_ARCHIVE:-} && -f ${TARBOOT_QEMU_ENROLLMENT:-} ]] || exit 2
            flags+=(-D TARBOOT_TEST_SIGNED)
            modules+=("$root/tarwin-loader/w0/Sources/TarwinW0Verify")
            cp "$TARBOOT_TEST_SIGNATURE" "$d/esp/BOOT.SIG"
            cat > "$d/verifier-heap.c" <<'EOF'
#include <stdint.h>
static unsigned char verifier_heap[1048576] __attribute__((aligned(64)));
uintptr_t tarboot_verifier_heap_base(void) { return (uintptr_t)verifier_heap; }
uintptr_t tarboot_verifier_heap_size(void) { return (uintptr_t)sizeof verifier_heap; }
EOF
            tarboot_swiftq "$bin/clang" -target "$arch-unknown-windows-msvc" -Wno-override-module -O2 -c "$d/verifier-heap.c" -o "$d/verifier-heap.obj"
            extra+=("$d/verifier-heap.obj")
            if [[ ${TARBOOT_BAD_SIGNATURE:-0} == 1 ]]; then
                flags+=(-D TARBOOT_BAD_SIGNATURE)
                tarboot_swiftq swift -e 'import Foundation; let u=URL(fileURLWithPath:CommandLine.arguments[1]); var b=try Data(contentsOf:u); guard !b.isEmpty else { exit(2) }; b[b.count-1] ^= 1; try b.write(to:u)' "$d/esp/BOOT.SIG"
            fi
        fi
        if [[ ${TARBOOT_TEST_TPM:-0} == 1 ]]; then flags+=(-D TARBOOT_TEST_TPM); fi
        if [[ ${TARBOOT_TEST_FLOOR:-0} == 1 ]]; then
            [[ ${TARBOOT_TEST_TPM:-0} == 1 ]] || { echo 'floor requires disposable TPM' >&2; exit 2; }
            flags+=(-D TARBOOT_TEST_FLOOR)
        fi
        if [[ ${TARBOOT_TEST_SECURE_FIRMWARE:-0} == 1 ]]; then
            [[ $arch == x86_64 ]] || { echo 'secure firmware fixture requires x86_64' >&2; exit 2; }
            flags+=(-D TARBOOT_TEST_SECURE_FIRMWARE)
        fi
        if [[ ${TARBOOT_TEST_DISPLAY:-0} == 1 ]]; then flags+=(-D TARBOOT_TEST_DISPLAY); fi
        if [[ ${TARBOOT_TEST_RNG:-0} == 1 ]]; then flags+=(-D TARBOOT_TEST_RNG); fi
        if [[ ${TARBOOT_TEST_SMP_TABLES:-0} == 1 ]]; then flags+=(-D TARBOOT_TEST_SMP_TABLES); fi
        if [[ ${TARBOOT_ENTER_W1_INTAKE:-0} != 1 ]]; then
            "$out/write-fixture" "$arch" "$d/esp/BOOT.TIR" "$d/FixtureHashes.swift"
            entry_source+=("$d/FixtureHashes.swift")
        fi
        # Architecture runtime modules are needed only by diagnostics that
        # consume their machine-specific translation or x64 CPU evidence.
        # AArch64 boot admission itself is decoded by tarboot's boot-half
        # implementation, so the ordinary signed W0 payload never links the
        # kernel architecture package.
        if [[ ${TARBOOT_TEST_TRANSLATION:-0} == 1 ]]; then
            modules+=("$root/tarwin-arch-aarch64/Sources/TarwinArchAarch64")
        fi
        if [[ $arch == x86_64 && ( ${TARBOOT_TEST_CPU:-0} != 0 || ${TARBOOT_TEST_MCA:-0} != 0 ) ]]; then
            modules+=("$root/tarwin-arch-x64/Sources/TarwinArchX64")
        fi
        # The signed QEMU W0 diagnostic still uses the shared certificate-chain
        # verifier in tarwin-loader; tarboot's own boot-half image inspection and
        # installation remain in Tarboot. Compile exactly that dependency when
        # the diagnostic enables signature verification. The production PE
        # payload boundary must not inherit this hosted verifier dependency.
        hosted=()
        if [[ ${TARBOOT_TEST_W1_EVIDENCE:-0} == 1 || ${TARBOOT_TEST_COLD_FENCE:-0} == 1 ||
              ${TARBOOT_TEST_KERNEL_INTAKE:-0} == 1 || ${TARBOOT_ENTER_W1_INTAKE:-0} == 1 ]]; then
            hosted=("$root/tarwin-security/Sources/TarwinSecurity"
                    "$root/tarwin-loader/Sources/TarwinLoader"
                    "$composition/Sources/TarbootPreflight")
        elif [[ -n ${TARBOOT_TEST_SIGNATURE:-} ]]; then
            hosted=("$root/tarwin-loader/Sources/TarwinLoader")
        fi
        for src in "$root"/{kcore/Sources/KCore,tarwin-boot/Sources/TarwinBoot,tarboot/Sources/Tarboot,tarwin-syscall/Sources/TarwinABI,tarwin-object/Sources/TarwinObject,tarwin-syscall/Sources/TarwinSyscall,tarwin-mm/Sources/TarwinMM,tarwin-time/Sources/TarwinTime,tarwin-sched/Sources/TarwinSched} \
                   ${hosted[@]+"${hosted[@]}"} "$composition/Sources/TarwinBootstrap" ${modules[@]+"${modules[@]}"}; do
                mod=$(basename "$src")
                sources=("$src"/*.swift)
                if [[ $mod == Tarboot ]]; then sources+=("$src/BootLoader"/*.swift); fi
                if [[ $mod == TarwinLoader && -n ${TARBOOT_TEST_SIGNATURE:-} &&
                      ${TARBOOT_TEST_W1_EVIDENCE:-0} != 1 && ${TARBOOT_TEST_COLD_FENCE:-0} != 1 &&
                      ${TARBOOT_TEST_KERNEL_INTAKE:-0} != 1 && ${TARBOOT_ENTER_W1_INTAKE:-0} != 1 ]]; then
                    # The signed W0 diagnostic needs tarwin-loader's image and
                    # certificate-chain parser, not its hosted verification or
                    # revocation adapters. Omitting those files also keeps the
                    # diagnostic independent of tarwin-security; TarwinW0Verify
                    # supplies the fixed-buffer signature implementations.
                    filtered_sources=()
                    for source in "${sources[@]}"; do
                        case $(basename "$source") in
                            CertificateSignatureVerification.swift|HybridSignatureVerification.swift|RevocationAdmission.swift|RuntimeIdentifiers.swift) ;;
                            *) filtered_sources+=("$source");;
                        esac
                    done
                    sources=("${filtered_sources[@]}")
                fi
                # Only the no-allocation boot-core half of memory management is
                # part of this freestanding diagnostic. Pager, user-address-space
                # and syscall composition files are kernel-hosted code and do not
                # belong in the PE payload.
                if [[ $mod == TarwinMM ]]; then
                    sources=(
                        "$src/Buddy.swift" "$src/PageHealth.swift" "$src/ReadQueuePins.swift"
                        "$src/Compressed.swift" "$src/CompressedSegment.swift" "$src/Zstd.swift"
                        "$src/BuddySet.swift" "$src/AllocatorEntries.swift" "$src/AllocatorStructure.swift"
                        "$src/PageFault.swift" "$src/HeapZone.swift"
                    )
                fi
                module_flags=("${flags[@]}")
                # TarwinMM represents optional hardware-tag entropy as a stored
                # callback. That representation is type-safe but rejected by the
                # frontend's lexical no-allocations check even when the boot-core
                # instantiations used here pass nil. The strict check still covers
                # tarboot and the rest of the firmware path; these allocator objects
                # themselves have caller-owned fixed storage.
                if [[ $mod == TarwinMM || $mod == TarwinSecurity || $mod == TarwinLoader || $mod == TarwinW0Verify ]]; then
                    module_flags=()
                    for flag in "${flags[@]}"; do
                        [[ $flag == -no-allocations ]] || module_flags+=("$flag")
                    done
                fi
                echo "tarboot firmware compile: $arch $mod" >&2
                tarboot_swiftq "$bin/swiftc" "${module_flags[@]}" -module-name "$mod" -emit-module -emit-module-path "$d/$mod.swiftmodule" "${sources[@]}"
        done
        heap_flags=()
        for flag in "${flags[@]}"; do
            [[ $flag == -no-allocations ]] || heap_flags+=("$flag")
        done
        echo "tarboot firmware compile: $arch TarbootHeapProbe" >&2
        tarboot_swiftq "$bin/swiftc" "${heap_flags[@]}" -module-name TarbootHeapProbe -emit-module -emit-module-path "$d/TarbootHeapProbe.swiftmodule" -emit-ir -o "$d/heapprobe.ll" "$here/HeapProbe.swift"
        probe_flags=("${flags[@]}")
        if [[ -n ${TARBOOT_TEST_SIGNATURE:-} ]]; then
            # Signed QEMU verification currently exercises the hosted parser
            # through the bounded diagnostic arena in Memory.swift. Tarboot's
            # own module remains lexically no-allocation; only this test
            # composition boundary relaxes the check.
            probe_flags=("${heap_flags[@]}")
        fi
        tarboot_swiftq "$bin/swiftc" "${probe_flags[@]}" -module-name Probe -emit-ir -o "$d/probe.ll" "$here/Probe.swift" "$here/Memory.swift" "$here/BootFileProbe.swift" "$here/MeasurementProbe.swift" "$here/ProcessorProbe.swift" "$here/SignedArchive.swift" ${entry_source[@]+"${entry_source[@]}"}
        if [[ $arch == riscv64 ]]; then
            edk=${EDK_BASETOOLS:?set EDK_BASETOOLS to built edk2 BaseTools for riscv64}
            tarboot_swiftq "$bin/clang" -target "$triple" -mcmodel=medany -msmall-data-limit=0 -mno-relax -flto -O2 -c "$d/probe.ll" -o "$d/main.o"
            tarboot_swiftq "$bin/clang" -target "$triple" -mcmodel=medany -msmall-data-limit=0 -mno-relax -flto -O2 -c "$d/heapprobe.ll" -o "$d/heapprobe.o"
            tarboot_swiftq "$bin/ld.lld" -m elf64lriscv -pie --no-dynamic-linker --emit-relocs --no-relax --gc-sections -e efi_main \
                -T "$edk/Scripts/GccBase.lds" --defsym=PECOFF_HEADER_SIZE=0x240 "$d/main.o" "$d/heapprobe.o" ${extra[@]+"${extra[@]}"} -o "$d/probe.elf"
            "$edk/Source/C/bin/GenFw" -e UEFI_APPLICATION -o "$image" "$d/probe.elf"
            code=riscv
        else
            # Use the PE target ABI for all foreign calls; the Swift frontend uses a
            # bare-metal triple because this distribution has no embedded UEFI stdlib.
            tarboot_swiftq "$bin/clang" -target "$arch-unknown-windows-msvc" -flto -Wno-override-module -O2 -c "$d/probe.ll" -o "$d/main.obj"
            tarboot_swiftq "$bin/clang" -target "$arch-unknown-windows-msvc" -flto -Wno-override-module -O2 -c "$d/heapprobe.ll" -o "$d/heapprobe.obj"
            tarboot_swiftq "$bin/lld-link" /subsystem:efi_application /entry:efi_main /nodefaultlib /opt:ref ${pe_flags[@]+"${pe_flags[@]}"} "/out:$image" "$d/main.obj" "$d/heapprobe.obj" ${extra[@]+"${extra[@]}"}
            code=$arch
        fi
        if [[ ${TARBOOT_TEST_SECURE_FIRMWARE:-0} == 1 ]]; then
            # Only disposable guest NVRAM and test keys in the private scratch
            # directory. Never read the host keychain, enroll keys on the host,
            # or install private keys on the guest ESP.
            umask 077
            code=x86_64-secure
            for key in pk kek db; do
                openssl req -x509 -newkey rsa:2048 -nodes -sha256 -days 1 -subj "/CN=Tarwin disposable $key/" \
                    -keyout "$d/$key.key" -out "$d/$key.crt" >/dev/null 2>&1
            done
            owner=$(uuidgen)
            virt-fw-vars --input "$fw/edk2-$vars-vars.fd" --output "$d/enrolled.fd" --secure-boot \
                --set-pk "$owner" "$d/pk.crt" --add-kek "$owner" "$d/kek.crt" --add-db "$owner" "$d/db.crt"
            cp "$d/enrolled.fd" "$d/vars.fd"
            "$out/run-firmware" "$arch" "$d" "$fw/edk2-$code-code.fd" unsigned-control
            cp "$d/enrolled.fd" "$d/vars.fd"
            osslsigncode sign -h sha256 -certs "$d/db.crt" -key "$d/db.key" -in "$image" -out "$d/signed.efi"
            mv "$d/signed.efi" "$image"
        else
            cp "$fw/edk2-$vars-vars.fd" "$d/vars.fd"
        fi
        if [[ ${TARBOOT_ENTER_W0:-0} == 1 ]] && LC_ALL=C grep -aFq 'TARWIN W0 PASS' "$image"; then
            echo "kernel-only pass marker found in EFI image" >&2; exit 1
        fi
        if [[ ${TARBOOT_ENTER_W1_INTAKE:-0} == 1 ]] && LC_ALL=C grep -aFq 'TARWIN-W1-KERNEL-REVERIFIED' "$image"; then
            echo 'kernel-only reverification marker found in EFI image' >&2; exit 1
        fi
        if [[ ${TARBOOT_ENTER_W1_INTAKE:-0} == 1 ]]; then
            cp "$TARBOOT_TEST_STAGE0_ARCHIVE" "$d/esp/BOOT.TIR"
            cp "$TARBOOT_W1_SIGNATURE" "$d/esp/BOOT.SIG"
        fi
        "$out/run-firmware" "$arch" "$d" "$fw/edk2-$code-code.fd"
    done
done
