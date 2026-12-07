import DocKit

/// Operator and validation contract for tarboot as a PE32+ UEFI application.
///
/// Converted from `tessera-packages/tarwin/tarboot/uefi/README.md`. The markdown original remains in the tree pending the
/// coordinated markdown-retirement migration; do not delete it in a conversion request.
/// The conversion preserves the source prose, tables, links and command
/// blocks as DocKit markdown nodes, represents lower-level headings as typed DocKit headings and
/// represents the first markdown heading by the page title. No source statement is intentionally
/// summarised or dropped.
@DocPage(title: "tarboot as a PE32+ UEFI application", path: "tarwin/boot/uefi-chain-operator-contract")
enum UEFIChainOperatorContract {
    static let content: [DocNode] = DocContentBuilder.build {
        DocMarkdown(#"""
        `tarboot` for UEFI systems (Tarwin.md sections 5, 6.2 and 6.6): the image
        firmware starts from the EFI system partition under Secure Boot. The boot
        logic is the `Tarboot` library; this folder holds what makes it a program.

        Entropy has provenance in every UEFI boot: boot seeds and kernel-placement
        samples are two independent TPM2_GetRandom results through the protected EFI
        TCG2 command transport. The UEFI RNG protocol is never used as entropy
        authority because even its RAW algorithm does not identify the physical
        source. Failed or partial TPM entropy leaves no partial seed.

        - `aarch64/Main.swift`: the boot sequence. It observes the section 5.2 facts
          (Secure Boot, UEFI and ACPI versions, IOMMU coverage, TPM state, entropy,
          memory, boot storage), admits every CPU from its own registers, then runs
          `enterMeasuredKernelOnUEFI` through to the section 6.6 transfer.
        - `aarch64/Machine.swift`, `aarch64/Entry.S`: register reads, per-CPU PSCI
          evidence and hold, cache maintenance, leaving firmware's translation,
          kernel entry, the stack probe, and the trust material built into the image.
        - `x64/Main.swift`: the same sequence for x64. Every CPU is admitted from
          its own CPUID leaves and VMX capability registers: firmware's
          multiprocessor services run the read on each application processor.
        - `x64/Machine.swift`, `x64/Entry.S`: those reads; the section 6.6 entry
          state (tarboot's own four-level identity map of all memory, entered
          through a 32-bit segment so it also leaves five-level paging, with
          firmware's global translations evicted; every other processor reset to
          wait-for-SIPI by an INIT); kernel entry with `rdi`
          holding the boot information block; the trust material (decision BO-069).
        - `rv64/Main.swift`: the same sequence for rv64. Every hart is admitted
          from its RHCT entry (ISA string and MMU type), the SBI version and the
          `vlenb` the hart itself reads: each other hart is started through SBI HSM
          for that read and stopped again. On the same visit each hart records
          whether landing pads and shadow stacks are in force for supervisor mode
          or its SBI firmware will grant them (`../soc/rv64/Integrity.S`, decision
          BO-076); a hart with neither is refused.
        - `rv64/Machine.swift`, `rv64/Entry.S`, `rv64/application.ld`: those reads;
          the section 6.6 entry state (HS-mode, firmware's translation dropped
          after ExitBootServices, every other hart stopped as SBI HSM reports it);
          kernel entry with `a0` the boot hart and `a1` the boot information block.
          The rv64 application carries landing pads like the raw payload, for
          firmware that runs it with them enforced (decision BO-079).
          No toolchain emits PE32+ for RISC-V: the image is a position-independent
          ELF copied out flat behind a PE32+ header written in `Entry.S`, whose
          entry applies the image's own relocations (decision BO-071).
        - `Support.swift`: what all three share: firmware text console, loader working
          memory, access to the built-in trust material, the refusal lines.
        - `build.sh <aarch64|x64|rv64> <output directory>`: builds `tarboot.efi`. It
          needs the release root and/or platform root and the train's revocation
          list (decision BO-057). The aarch64 image is compiled for strict
          alignment: after ExitBootServices it runs with the MMU off, where an
          unaligned access faults (decision BO-063).
        - `qemu/run.sh`: starts the image under EDK II on QEMU from an NVMe disk,
          with swtpm holding Tarwin's NV indices (decision BO-054): `virt` at EL2,
          `q35` with `TARBOOT_ARCH=x64`, or the RISC-V `virt` in HS-mode with
          `TARBOOT_ARCH=rv64`. Started directly, tarboot refuses that
          firmware for its UEFI 2.70 and old ACPI (TARWIN-B0004). The aarch64 CPU
          survey, PSCI hold and section 6.6 transfer are run by
          `../tests/AArch64TransferProbe`. On x64 it then
          refuses QEMU's CPU, which has no CET (TARWIN-B0004 again): no emulated
          x64 CPU meets section 5.1. On a host processor through KVM the chain
          below boots the test kernel; `../tests/X64TransferProbe` additionally
          proves the processor hold and page-table transfer from outside the guest.
          On rv64 the EDK II build
          QEMU ships has no Secure Boot and no TPM driver, and tarboot refuses it at
          the first of those facts; the hart survey and the section 6.6 transfer
          are run by `../tests/RV64TransferProbe`. With firmware that programs the
          RISC-V IOMMU before boot-device access, `TARBOOT_RV64_IOMMU=1` adds QEMU's
          platform IOMMU to the machine; QEMU 11 or later is required so its RIMT
          covers every requester ID, while the stock machine remains without one
          because an unprogrammed IOMMU would keep firmware from reading the disk.
        - `qemu/platform`: a stand-in for firmware that meets section 5.2's version
          rows, for QEMU only and not part of tarboot. Firmware starts it; it reports
          UEFI 2.10 and ACPI 6.5 and has firmware load and start tarboot
          (`TARBOOT_PLATFORM_STANDIN=1` for `run.sh`; decisions BO-066 and BO-092).
          It builds for aarch64, x64 and rv64; on x64 it is for a host-processor
          machine, since no QEMU-emulated x64 CPU meets section 5.1. The rv64 image
          uses the same flat PE32+ form as tarboot's rv64 application (decision
          BO-094), and the rv64 validation machines need a Secure Boot EDK II build
          QEMU does not ship.
          On aarch64 the stand-in's published device tree describes the machine
          (`platform/DeviceTree.swift`): installed RAM from the SMBIOS memory
          devices with the memory map as its floor (firmware's framebuffer and
          management reservations do not shrink the machine), every processor and
          the GIC distributor, redistributor region and translation
          service from the machine's own MADT, the SMMUv3 base and interrupts from
          the machine's own IORT, the processor topology and cache description,
          the fixed PCIe host bridge with its MSI and IOMMU translation maps, the
          architectural timer with its EL2 virtual interrupt, the performance
          monitor and the GIC's virtual-interface maintenance interrupt, the
          real-time clock, the GPIO power key, the platform bus with the machine's
          thirty-two virtio-mmio transports, the flash banks, the fixed peripheral
          clock, PSCI, the console UART and its aliases and the firmware
          configuration device — what a kernel composition reading its interrupt
          controller, processors and PCI translation evidence from the device tree
          needs of the machine it really runs on. The fixed devices carry the same
          values QEMU's own device tree statement of `virt` carries for the machine
          `run.sh` starts. What the machine cannot tell leaves the tree the empty
          root node it was before, as it stays on x64 and rv64. `platform/check-tree.sh`
          compiles the same source on the host, builds the tree of a synthetic
          machine and requires the
          description in it after a strict structural read; the generated tree
          is also accepted by `armFirmwareInterrupts(deviceTree:)` in
          tarwin-arch-aarch64, the kernel composition's own reader, finding the
          distributor and every timer interrupt. With qemu-system-aarch64 on PATH
          the same check dumps the tree QEMU writes for the machine `run.sh` starts
          and `check-qemu-exact.py` requires every node and property of the fixed
          machine design to be byte-identical, but the generated `chosen` seeds the
          stand-in must not fabricate and the memory size the SMBIOS evidence
          decides.
        - Device-tree overlays: UEFI's required description is ACPI, but firmware
          may also publish a flattened device tree. When it does and the measured
          boot set carries overlays, the application merges them into a loader-owned
          copy before kernel installation and hands that copy over; when firmware
          publishes no tree, overlays remain inert signed payload (decision BO-098).
        - `qemu/boot.sh <work directory>`: packs and signs a complete section 6.3
          boot set and boots it through the unchanged application, behind the
          stand-in with Secure Boot enforcing, to the test kernel of
          `../soc/qemu/kernel` (which builds for x64 as well; decision BO-093).
          The stand-in also publishes the machine device tree described above, so
          the kernel's overlay check is the UEFI merge of BO-098 rather than a
          raw-path artifact. Passes when two boots reach `BOOT-TEST PASS` at different
          placements and a third, with developer mode set in the protected
          slot object, reports and measures it and leaves it set (decision BO-077).
          Then the test kernel commits a panic record and resets the machine
          (`TARBOOT_PANIC_RESET=1` of `run.sh`, which names a file in QEMU's firmware
          configuration for the kernel to find), and the boot firmware starts next
          has to be handed that record intact (decision BO-081); and a boot of a
          tarboot built with the set's root as the root the machine's owner enrolled
          (`TARBOOT_ROOT=platform`) has to report a standard installation.
          Needs `EDK2_CODE`, an `EDK2_VARS` that enforces
          Secure Boot, `SECURE_BOOT_KEY` and `SECURE_BOOT_CERT` for a key in its
          `db`, and an OpenSSL with ML-DSA (`OPENSSL`).
        - `qemu/secure-boot-vars.sh <EDK II variable store template> <output directory>`:
          makes the Secure Boot pieces the two runners ask for — a fresh disposable
          signing key pair and a copy of the given variable store enforcing Secure
          Boot with that key's certificate as its platform key, key-exchange key
          and `db` entry, so any formatted store of the machine's architecture
          serves, blank flash included: the aarch64 `AAVMF_VARS` (padded to 64 MiB
          as distributions ship it), the x64 `OVMF_VARS` or the rv64 store QEMU
          ships. Needs virt-fw-vars (the virt-firmware Python package).
        - `qemu/slots.sh <work directory>`: section 6.5 on the same path, with the
          scenarios of `../soc/qemu/slots.sh`: slot tries and fallback across the
          cold restarts tarboot asks firmware for, the anti-rollback counter, the
          recovery set (on a second disk, the recovery volume) and the stop when
          nothing is bootable. Needs what `boot.sh` needs.
        - `qemu/tarwin.sh <work directory> <directory holding tarwin-kernel-<arch>.elf>`:
          boots the composed Tarwin kernel (`tessera/build/tarwin-kernel`) as the
          kernel of a signed set through the unchanged application, behind the
          stand-in with Secure Boot enforcing, and reads the stage it reached from
          its boot record with `../soc/qemu/kernel_stage.py` through the QEMU
          monitor (`TARBOOT_INSPECT` of `run.sh`; decision BO-084). `TARBOOT_ARCH`
          is aarch64, x64 or rv64; x64 needs a host processor under KVM and rv64
          needs Secure-Boot-enforcing firmware, as above. Passes when two boots
          report the measured and installed kernel before ExitBootServices and
          reach the established stage or a later one at different virtual bases.
          Needs what `boot.sh` needs and QEMU 10.1 or later, which that kernel
          requires.

        The TPM's anti-rollback counter on a UEFI machine is written by its own
        index and write-locked by tarboot on every boot, because firmware closes the
        platform hierarchy before it starts tarboot (decision BO-067).

        The application keeps 1 MiB of memory for the kernel's panic record and
        claims the same pages at every boot. That claim is the first loader
        allocation of the boot: the fresh-placement memory-map scan uses fixed image
        storage, so even tarboot's ordinary working arena cannot be put over the
        previous record before the claim. The variable `TarwinPanicRecord`
        (boot-services access only) holds their address (decision BO-081). The
        aarch64 machine has a display firmware drives
        (`ramfb`), and the test kernel has to be told of its framebuffer and draw to
        it (decision BO-082).

        Installed memory is what firmware's SMBIOS memory devices state, and never
        less than the memory map describes (decision BO-083): firmware keeps the
        `ramfb` framebuffer out of the map's memory, and the machine of exactly
        16 GiB still has to be admitted.

        Decisions BO-057 (the application, its trust material, CPU probing),
        BO-058 (boot storage facts and the time signatures are checked at) and
        BO-073 (UFS boot storage: the host controller reads the device's Device and
        Geometry descriptors).

        A refusal before ExitBootServices prints its section 35 code and one line
        naming the reason, then returns an error status so firmware moves to its
        next boot option. A refused boot set is charged to its slot first, and when
        another selection is left the application restarts the machine instead
        (decision BO-062).
        """#)

        // tarwin-operator-conversion-source-end
    }
}
