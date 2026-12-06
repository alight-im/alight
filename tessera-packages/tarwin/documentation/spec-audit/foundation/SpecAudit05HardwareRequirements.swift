import DocKit

/// Specification audit for §5, Hardware requirements. Status: Partial.
///
/// Converted at full fidelity from `tessera-packages/tarwin/docs/spec-audit.md` lines 12042–12689.
/// The markdown original remains canonical until the DocKit pipeline renders this tree end-to-end.
@DocPage(title: "§5 Hardware requirements — Partial", path: "tarwin/spec-audit/foundation/05-hardware-requirements")
enum SpecAudit05HardwareRequirements {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Status: Partial")
            .docAttribute("audit-status", "partial")

        DocText(#"""
        This page preserves every requirement audit, mechanism, partial-mechanism and gap assessment, evidence citation and unresolved gap from the markdown ledger. The original audit-entry order, hard-wrapped evidence lines and list nesting are preserved. Ledger prose is carried in DocKit markdown nodes, so inline code spans, emphasis and links remain exact markdown rather than being flattened or stripped. Markdown list markers are represented as typed DocKit list levels rather than substitute visible glyphs. A parent bullet continuation that resumes after nested rows is a separate unlisted node whose zero-based parent level is carried in `audit-continuation-level` metadata; its minimum continuation indentation is structural and removed, while every other continuation indentation remains exact. Every payload node carries one-based `audit-node-index` and exact `audit-node-source-lines` provenance metadata. Source span: `tessera-packages/tarwin/docs/spec-audit.md` lines 12042–12689. The markdown original remains canonical until the DocKit pipeline renders this tree end-to-end; this conversion does not delete or rewrite it.
        """#)
            .docAttribute("audit-source-path", "tessera-packages/tarwin/docs/spec-audit.md")
            .docAttribute("audit-source-lines", "12042-12689")
            .docAttribute("audit-source-sha256", "dd6be70e238e5add99a04d958dd5919ca2293e25c80d133c602bd0d0f621ef03")

        DocText("Requirement and evidence ledger").docHeading(1).tocID("requirement-and-evidence-ledger")

        DocMarkdown(#"""
        Folded at 17360 (the changes of 17354 and 17360; read, not run), §5.1 and
          §5.2. rv64 processor-feature admission now rejects bit 31 or any higher
          reserved bit in the SBI specification-version word instead of treating that
          malformed firmware evidence as a large major version. The aarch64
          written-instruction cache primitive now has one-CPU QEMU execution evidence:
          the probe executes stale A64 instructions, rewrites a line-crossing body,
          republishes exact narrow and unaligned byte ranges through the production
          `armSynchronizeInstructionCache` primitive and rejects empty or overflowing
          ranges before cache maintenance. This is emulator evidence on one cache
          implementation, not physical-cache, multiprocessor or complete loader
          acceptance evidence. No status change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "1")
            .docAttribute("audit-node-source-lines", "12044-12054")

        DocMarkdown(#"""
        Folded at 16204 (the change of 16183; read, not run), §5.2's hosted
          development boundary. The hosted package now declares the macOS 26 floor in
          its manifest and fills entropy through Darwin's non-failing kernel entropy
          interface there, retaining bounded `getentropy` chunks elsewhere. This
          repairs a host-platform development mechanism only; it is not evidence of a
          target machine's hardware entropy source or of boot randomness composition.
          No status change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "2")
            .docAttribute("audit-node-source-lines", "12056-12062")

        DocMarkdown(#"""
        Folded at 16161 (the changes of 15922, 15932, 15934, 15993 and 16002; read,
          not run), §5.1 and §5.2. Firmware-table roots in the boot handoff now carry
          format-specific alignment and backed structural-prefix evidence instead of
          being believed from one base address (BO-099). The x64 processor-evidence
          snapshot widens once to prove the complete AVX10.2 and APX publication
          closures, including their XSAVE state, and leaves rows beyond a processor's
          reported leaf coverage inadmissible (BO-100). rv64 terminal power-off/reset
          is the mandatory SBI SRST primitive and x64 terminal reset the validated ACPI
          FADT reset register, both fail-closed when firmware does not describe an
          exact primitive (AR-077, AR-078). CPU bring-up probe composition is also
          checked end to end in the boot-evidence harness. These are architecture and
          harness mechanisms; no new physical-processor admission evidence is claimed.
          No status change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "3")
            .docAttribute("audit-node-source-lines", "12064-12076")

        DocMarkdown(#"""
        Folded at 15879 (the change of 15854, AA-085; read, not run), the
          aarch64 architecture primitive needed by loaders and debugger
          instruction writes. Written-instruction cache synchronization is now
          defined over an exact nonempty representable byte range: the port
          reads `CTR_EL0`, uses the smaller architectural instruction/data
          minimum line stride, cleans every touched data line to the point of
          unification, invalidates the matching instruction lines, orders the
          phases with inner-shareable barriers and returns after `ISB`
          (`tarwin-arch-aarch64/Sources/TarwinArchAarch64/InstructionCache.swift`).
          Cross-processor stop/restart discipline, mapping lifetime and write
          permission remain composition obligations rather than hidden effects.
          **Gap:** at 15879 no source outside the package's tests names
          `armSynchronizeInstructionCache`, so neither a loader nor the debug
          stub yet uses the primitive. No status change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "4")
            .docAttribute("audit-node-source-lines", "12078-12091")

        DocMarkdown(#"""
        Folded at 15783 (the change of 15760, AR-076; read, not run), §5.1
          and §6.7. rv64 kernel admission now proves the requested Zicfilp
          landing-pad and Zicfiss supervisor-shadow-stack enforcement in the
          primary, secondary and suspend-resume entries before any kernel code
          that depends on them, preserving the architectural handoff registers
          and every borrowed trap-control register including `stval`
          (`tarwin-arch-rv64/Sources/TarwinArchRv64Asm/Entry.S`,
          `tessera/build/tarwin-kernel/Sources/TarwinKernel/ArchRv64.swift`).
          Firmware or hardware that ignores either mandatory enforcement now
          terminates in the bad-boot path rather than entering an unprotected
          kernel. Positive execution still requires CFI-capable hardware or a
          newer emulator; this is fail-closed admission evidence, not a run of
          the protected kernel. No status change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "5")
            .docAttribute("audit-node-source-lines", "12093-12105")

        DocMarkdown(#"""
        Folded at 15432 (the changes of 15329, 15341 and 15357; read, not
          run), §5.1. rv64 evidence now validates the RVA23 user and supervisor
          closures, exact hypervisor/Sstc/Svpbmt/Svinval/Svnapot/Sv48,
          Zicfiss/Zicfilp, AIA and SBI 2.0 facts in one fail-closed snapshot
          (`tarwin-arch-rv64/Sources/TarwinArchRv64/ProcessorFeatures.swift:1`
          to `:170`). Every hart publishes its own evidence before it may come
          online; the machine-wide gate refuses unpublished evidence, intersects
          optional features and requires one valid uniform vector length
          (`tessera/build/tarwin-kernel/Sources/TarwinKernel/ArchRv64.swift:845`
          to `:898`). x64 likewise publishes only after validating its exact
          x64.v3/CET/x2APIC/counter/hypervisor closure, with
          `archPrepareMemoryTagging` proving every online processor published
          before heap use (`ArchX64.swift:620` to `:643`). This is real
          linked-kernel enforcement, still not physical heterogeneous-fleet
          evidence. No status change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "6")
            .docAttribute("audit-node-source-lines", "12108-12122")

        DocMarkdown(#"""
        Folded at 15319 (the change of 15241; read, not run), §5.1 x64. The
          linked kernel's `enableProcessorFeatures` now reads CPUID and the VMX
          capability MSRs on the processor being enabled, requires the x64.v3
          baseline, CET, SMEP/SMAP/UMIP, x2APIC, the invariant counter and one
          exact VMX/EPT or SVM/NPT interface, and refuses the processor rather
          than treating those as optional conveniences
          (`tessera/build/tarwin-kernel/Sources/TarwinKernel/ArchX64.swift:80`
          to `:112`). The architecture package pairs each CPU's CPUID evidence
          with its hypervisor evidence (`X64CPUFeatureEvidence`) and folds a
          machine-wide admission/optional-feature intersection without allocation
          (`tarwin-arch-x64/Sources/TarwinArchX64/ProcessorFeatures.swift:182`
          to `:270`). This is real linked-composition mechanism, strengthening
          the boot-processor admission path; it is still source evidence only —
          no machine boot was run here — and heterogeneous machines need the
          hypervisor composition to refuse mixed VMX/SVM execution rather than
          treating hardware admission as a uniform interface. No status change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "7")
            .docAttribute("audit-node-source-lines", "12124-12139")

        DocMarkdown(#"""
        Folded at 15225 (the change of 15184, with the decision-number repair
          of 15219; read, not run), §5.2 root of trust. The hosted machine's
          secure element is a DICE part with monotonic counters and sealed
          slots (`tarwin-arch-hosted/Sources/TarwinArchHostedMachine/SecureElement.swift:3`,
          `:108` to `:127`), and `TarwinArchHostedBoot` now binds tarwin-boot's
          production `SecureElementRegisters` driver directly to that mailbox
          (`tarwin-arch-hosted/kernel-ports/Sources/TarwinArchHostedBoot/SecureElementWindow.swift:4`).
          Its stated tests derive measurements, use counters, seal and unseal to
          the measurement chain, and treat a hung part as transport failure.
          This is hosted platform evidence only: no physical TPM or secure
          element, no real boot chain and no linked target kernel composition is
          shown. No status change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "8")
            .docAttribute("audit-node-source-lines", "12142-12153")

        DocMarkdown(#"""
        Folded at 13808 (the change of 13748, AA-077; read, not run): aarch64
          RAS evidence is normalized before cross-core comparison. FEAT_RASv1p1 is
          recognized both as the direct RAS field value and as the original RAS
          implementation value qualified by `RAS_frac`
          (`tarwin-arch-aarch64/Sources/TarwinArchAarch64/ProcessorFeatures.swift:149`
          to `:155`), so heterogeneous cores that report the same error-record
          architecture through the two architected encodings no longer shrink the
          machine-wide feature intersection. This is processor-feature decoding
          evidence only; it does not change which kernel composition consumes RAS
          evidence. No status change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "9")
            .docAttribute("audit-node-source-lines", "12155-12164")

        DocMarkdown(#"""
        Feature discovery exists per architecture (`tarwin-arch-aarch64`,
          `tarwin-arch-x64`, `tarwin-arch-rv64`: PAuth, BTI, MTE, GCS, CET, LA57,
          Sv48, Zicfiss and others appear in source).
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "10")
            .docAttribute("audit-node-source-lines", "12166-12168")

        DocMarkdown(#"""
        §5.1 ("A system whose CPUs do not all meet the mandatory column is not
          supported"), read at 2449: each architecture has a processor-set type
          that accumulates every CPU's decoded features and answers `supportsTarwin`
          only when all of them meet the mandatory column, and counts an optional
          feature as present only when every CPU has it: `ArmProcessorSetFeatures`
          (`tarwin-arch-aarch64/Sources/TarwinArchAarch64/ProcessorFeatures.swift`),
          `X64ProcessorSetFeatures`
          (`tarwin-arch-x64/Sources/TarwinArchX64/ProcessorFeatures.swift:254`,
          VMX or SVM closure included) and `RvProcessorSetFeatures`
          (`tarwin-arch-rv64/Sources/TarwinArchRv64/ProcessorFeatures.swift:304`,
          the RVA23S64 closure). The loader has a baseline feature set
          (`tarwin-loader/Sources/TarwinLoader/BaselineFeatureSet.swift`).
          The linked aarch64 kernel reads it (AA-054): `processorFeatures()` in
          `tessera/build/tarwin-kernel/Sources/TarwinKernel/ArchAarch64.swift`
          returns nil for a processor that does not meet the column, and the
          physical stage halts before translation is on.
          **Gap:** no other kernel source outside tests reads `supportsTarwin` of
          any of the three, so the linked x64 and rv64 kernels do not refuse a
          machine on it; the linked x64 kernel applies its speculation admission
          only (Overall 1). The aarch64 composition starts one processor, so the
          set it checks has one member.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "11")
            .docAttribute("audit-node-source-lines", "12169-12189")

        DocMarkdown(#"""
        Re-read clause by clause at 2604. This entry said until then that
          `tarboot` does not refuse a machine and left three §5.2 rows "to
          verify"; both were wrong for aarch64. `tarboot` has its own admission,
          apart from the kernel's `supportsTarwin`, and both aarch64 payloads run
          it before anything is loaded:
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "12")
            .docAttribute("audit-node-source-lines", "12190-12194")

        DocMarkdown(#"""
        §5.1, every CPU from its own registers:
            `admitAArch64ProcessorEvidence`
            (`tarboot/Sources/Tarboot/AArch64ProcessorAdmission.swift:36`) decodes
            the `aarch64.base` fields, EL2 with VHE, PAN2, the 16 KiB granule, the
            GICv3 system-register interface and the timer frequency; the UEFI
            payload admits the boot CPU and probes each other CPU of the firmware
            inventory (`tarboot/uefi/aarch64/Main.swift:218`, `:225`), the SoC
            payload does the same (`tarboot/soc/aarch64/Main.swift:245`), and
            `addProcessor` (`tarboot/Sources/Tarboot/Platform.swift:91`) refuses
            the machine on the first CPU that misses the column and intersects the
            optional features ("features count as present only if every core has
            them"). PSCI 1.1: `validTarwinPSCIVersion`
            (`tarwin-boot/Sources/TarwinBoot/PSCIProcessorState.swift:13`) inside
            `admitAArch64SecondaryCPUHold`. A refusal prints `TARWIN-B0004` with
            the reason (`uefi/aarch64/Main.swift:128`).
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "13")
            .docAttribute("audit-node-source-lines", "12195-12209")

        DocMarkdown(#"""
        §5.2, every row: `admitsPlatform` (`Platform.swift:52`) refuses
            without verified boot, an IOMMU covering every DMA-capable device, a
            protected root with a monotonic counter and sealed storage, or an
            entropy source (`:53`); below UEFI 2.9 or ACPI 6.4 on UEFI systems
            (`:59`) and below device tree 0.4 otherwise (`:65`); below 8 GiB on a
            phone or tablet and 16 GiB elsewhere, or 256 GB of storage (`:69`);
            below NVMe 1.4 or UFS 4.0 (`:74`, `:76`). `admitTarwinPlatform`
            (`:129`) returns the token boot preparation requires. The UEFI payload
            observes each fact (`uefi/aarch64/Main.swift:188` to `:198`;
            installed memory from the SMBIOS memory devices and never less
            than the memory map describes, decision BO-083; IOMMU
            coverage from DMAR, IVRS or IORT,
            `tarboot/Sources/Tarboot/FirmwareTables.swift:263`, BO-056).
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "14")
            .docAttribute("audit-node-source-lines", "12210-12222")

        DocMarkdown(#"""
        §5.1 rv64: the raw payload admits every hart through
            `admitRV64ProcessorEvidence` (`tarboot/soc/rv64/Main.swift`,
            `admitMachineProcessors`), on evidence read from the hart's device
            tree node (`tarwin-boot/Sources/TarwinBoot/RV64TreeEvidence.swift`),
            SBI and the hart's own `vlenb` (BO-068). Run on QEMU 10.1 `virt`,
            where the harness names `ss1p13` for the harts.
            The rv64 application (`tarboot/uefi/rv64`, BO-071) admits every hart
            through the same function on evidence from the hart's RHCT entry
            (`tarwin-boot/Sources/TarwinBoot/RV64TableEvidence.swift`,
            `firmwareRV64ProcessorEvidence` in
            `tarboot/Sources/Tarboot/FirmwareTables.swift`); on QEMU 10.1 under
            EDK II `tarboot/tests/RV64TransferProbe` shows every hart's evidence
            and the shortfall "a hart is below RVA23S64". IOMMU coverage on rv64
            is read from RIMT (`rimtCoversAllDevices`,
            `tarboot/Sources/Tarboot/FirmwareIOMMU.swift`, BO-071).
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "15")
            .docAttribute("audit-node-source-lines", "12223-12237")

        DocMarkdown(#"""
        §5.1 x64: the x64 application (`tarboot/uefi/x64`, BO-069) admits
            every processor through `admitX64ProcessorEvidence`
            (`tarboot/uefi/x64/Machine.swift`, `surveyProcessors`), on CPUID and
            VMX capability words each processor reads itself; firmware's
            multiprocessor services run the read on the application processors
            (`tarboot/Sources/Tarboot/FirmwareProcessorService.swift`). Run on
            QEMU `q35` under EDK II with Secure Boot enforcing: the application
            refuses the machine with TARWIN-B0004, "a CPU lacks CET shadow
            stacks". Gap: no emulated x64 CPU meets the column, so an admitted
            x64 machine has not been observed; SVM machines are decoded
            (`X64ProcessorAdmission.swift`) but the read of AVIC evidence has
            never run on AMD hardware.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "16")
            .docAttribute("audit-node-source-lines", "12238-12249")

        DocMarkdown(#"""
        §5.1 rv64 ("AIA (Ssaia, IMSIC, APLIC)"), BO-072: tarboot's rv64
            admission takes, beside the `Ssaia` bit, each hart's interrupt
            evidence from the platform description
            (`tarwin-boot/Sources/TarwinBoot/RV64InterruptEvidence.swift`: a
            supervisor-level IMSIC interrupt file for the hart and an APLIC that
            delivers to that IMSIC by message; from the device tree on the raw
            payload, `tarboot/soc/rv64/Main.swift`, from the MADT in the
            application, `tarboot/uefi/rv64/Machine.swift`), and
            `admitRV64ProcessorEvidence`
            (`tarboot/Sources/Tarboot/RV64ProcessorAdmission.swift`) refuses a
            hart without all three. Tests `RV64InterruptEvidenceTests`,
            `rv64BootAdmissionNeedsTheInterruptFileAndTheWiredDomainBesideSsaia`.
            **Gap:** the kernel side is unchanged (`RvProcessorSetFeatures` takes
            the extension bit only).
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "17")
            .docAttribute("audit-node-source-lines", "12250-12263")

        DocMarkdown(#"""
        **Gap, §5.2 SoC path:** on the SoC payload the IOMMU, verified-boot
            and storage rows are what the boot chain declares in the device tree
            (`tarwin,iommu-covers-all`, `tarwin,verified-boot`,
            `tarwin,boot-storage`,
            `tarboot/Sources/Tarboot/SoCChainEvidence.swift:48`), not what
            `tarboot` observes, and the root of trust is a TPM 2.0 only
            (`soc/aarch64/Main.swift:225`, "no TPM 2.0 root of trust"): "a SoC
            secure element implementing DICE" is not accepted as one there,
            although `tarwin-boot/Sources/TarwinBoot/Dice.swift` exists. (The
            root-of-trust half is closed by BO-080; see the re-read below.)
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "18")
            .docAttribute("audit-node-source-lines", "12264-12273")

        DocMarkdown(#"""
        §5.2 ("A device not behind an IOMMU is never given to a driver"), read
          at 2604: a registry record's IOMMU group is optional
          (`tarwin-device/Sources/TarwinDevice/HardwareRegistry.swift:59`), and
          `assign` returns no lease for a node without one (`:603`). **Gap:**
          `TARWIN-D0001`, the diagnostic §35 gives this case, is never
          constructed (`DeviceDiagnosticCode.deviceWithoutIommuCoverage`,
          `DriverRestart.swift:45`, has no user outside the trace catalogue; see
          §35).
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "19")
            .docAttribute("audit-node-source-lines", "12274-12281")

        DocMarkdown(#"""
        **Gap, §5.3 ("Tarwin exposes the hardware facts that policy reads
          (`System.info`)"), read at 2604:** the call provider exists
          (`tarwin-syscall/providers/Sources/TarwinKernelCalls/SystemInfoCalls.swift`)
          and ends at `SystemInfoContext.copyInfo`, whose only conformers are in
          tests and LibTessera's target probe. No kernel source fills the six
          topics from the admitted hardware, so nothing exposes the facts.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "20")
            .docAttribute("audit-node-source-lines", "12282-12287")

        DocMarkdown(#"""
        Gap: no run on a reference device (§5.2, §5.3).
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "21")
            .docAttribute("audit-node-source-lines", "12288-12288")

        DocMarkdown(#"""
        Folded at 4111 (AH-045, the change of 3886; read, tests not run),
          §5.2 on the hosted machine: every `HostedResetDomain` owns a TPM 2.0
          behind the FIFO register window
          (`tarwin-arch-hosted/Sources/TarwinArchHostedMachine/RootOfTrust.swift`,
          `Digest.swift`; `Tests/TarwinArchHostedMachineTests/RootOfTrustTests.swift`).
          It is a device of the hosted machine model for code that drives a
          TPM; `HostedTPM` has no user outside its package, so no boot path
          measures into it and it is not evidence for a root of trust on a
          target. The gaps above stand.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "22")
            .docAttribute("audit-node-source-lines", "12289-12297")

        DocMarkdown(#"""
        Folded at 4254 (AH-046, the change of 4236; read, tests not run),
          §5.2 ("sealed storage") on the hosted machine: the same TPM now runs
          HMAC, policy and trial sessions and the policy commands, so an NV
          index whose read needs a policy over the PCRs releases its contents
          only to a session whose digest matches (`RootOfTrust.swift`, three
          session slots; `RootOfTrustTests.swift`, with a parity scenario
          against `swtpm`). `HostedTPM` is still constructed only by
          `HostedResetDomain` (`Reset.swift:55`) and driven only by its tests:
          nothing seals a key of section 32 into it, and the gaps above stand.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "23")
            .docAttribute("audit-node-source-lines", "12298-12306")

        DocMarkdown(#"""
        Folded at 4581 (AH-048, the change of 4542; read, tests not run):
          the hosted machine has a 16550A serial port
          (`tarwin-arch-hosted/Sources/TarwinArchHostedMachine/SerialPort.swift:55`,
          `HostedSerialPort`), eight byte-wide registers mapped as device
          memory, with FIFOs, the divisor latch, loopback, overrun and its
          interrupt line; `Tests/TarwinArchHostedMachineTests/SerialPortTests.swift`
          (ten tests) and a benchmark (`Benchmarks.swift:911`). It is a device
          model for the code that will drive the early console (§4.2, §6.6)
          and the debugger's serial line (§28.5): no source outside the
          package constructs a `HostedSerialPort`, and no kernel package has a
          16550A driver for it to run. The gaps above stand.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "24")
            .docAttribute("audit-node-source-lines", "12307-12317")

        DocMarkdown(#"""
        Re-read clause by clause at 5363 (last at 2604). What the entries
          above say of the mandatory column and of §5.2 was found again, with
          these changes and additions:
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "25")
            .docAttribute("audit-node-source-lines", "12319-12321")

        DocMarkdown(#"""
        Moved, not changed: the SoC payloads' platform admission is now
            shared (`tarboot/soc/Boot.swift`), and the root-of-trust refusal
            is at `:209` ("no TPM 2.0 root of trust"), followed by "the
            platform does not meet section 5.2" (`:225`). No DICE secure
            element is accepted there; the gap stands.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "26")
            .docAttribute("audit-node-source-lines", "12322-12326")

        DocMarkdown(#"""
        Root of trust, closed in code by BO-080: the payload opens a TPM
            or, without one, a SoC secure element implementing DICE
            (`tarboot/soc/RootOfTrust.swift`, `PayloadRoot.open`), found by a
            `tarwin,secure-element` node; the floor is its counter 0, the slot
            state its counter 1, the measurement one `derive`
            (`tarboot/Sources/Tarboot/SoCSecureElement.swift`). Tests:
            `tarboot/tests/SecureElement` against the hosted machine's secure
            element, `SoCSecureElementTests`. **Gap:** not booted on a
            machine: QEMU has no such part, so the element path of the payload
            is compiled for aarch64 and rv64 only. The declared IOMMU,
            verified-boot and storage rows are unchanged.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "27")
            .docAttribute("audit-node-source-lines", "12327-12337")

        DocMarkdown(#"""
        §5.1, kernel side: unchanged. `supportsTarwin` of a processor set
            is read by one source outside the architecture packages and tests,
            `tessera/build/tarwin-kernel/Sources/TarwinKernel/ArchAarch64.swift:65`.
            The linked x64 and rv64 kernels still refuse no machine on it.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "28")
            .docAttribute("audit-node-source-lines", "12338-12341")

        DocMarkdown(#"""
        **§5.1, the column "Used when present", read feature by feature
            for the first time.** A feature is "used" when a source other than
            the decoder acts on it; none of what follows runs in a linked
            kernel except where section 8's entry says so.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "29")
            .docAttribute("audit-node-source-lines", "12342-12345")

        DocMarkdown(#"""
        aarch64. Used by architecture code: MTE2 and MTE3
              (`tarwin-arch-aarch64/Sources/TarwinArchAarch64/MemoryTagging.swift`),
              GCS (`KernelThreadStack.swift`, `ExceptionStack.swift`), EPAN
              (`ControlFlowIntegrity.swift:106`), LPA2 at both stages
              (`StageOne.swift`, `tarwin-hv/Sources/TarwinHV/ArmStageTwo.swift`),
              SVE2 and SME2 (`ScalableVectorState.swift`,
              `LazyVectorControl.swift`). FPAC is decoded and required by the
              security enforcement set when present
              (`tarwin-security/Sources/TarwinSecurity/SecurityEnforcement.swift:124`).
              GICv4.1 is decoded (`ProcessorFeatures.swift:120`) and the ITS
              source states that the physical-MSI path does not use the vPE
              commands (`GICv3ITS.swift:31`); the only other source that
              names it is the hosted machine's direct-injection
              model of it (`tarwin-arch-hosted/Sources/TarwinArchHostedMachine/DirectInjection.swift:4`).
              **Gap:** FEAT_NV2 and FEAT_RME are decoded
              (`ProcessorFeatures.swift:131`, `:132`) and no other source
              names them: there is no nested virtualization on aarch64 and no
              Arm CCA realm support.
        """#)
            .docListItem(level: 3)
            .docAttribute("audit-list-level", "2")
            .docAttribute("audit-node-index", "30")
            .docAttribute("audit-node-source-lines", "12346-12363")

        DocMarkdown(#"""
        x64. Used: LA57 (`CPUStart.swift`, `InitialState.swift`), PKS
              (`SupervisorProtectionKeys.swift`), AVX-512 with AVX10 on the
              same state image (`EagerAVX512State.swift:37`), AMX through XFD
              (`LazyAMXState.swift`). **Gaps:** FRED, TDX and SEV-SNP are named
              by no source of `tarwin/` or of the linked kernel (searched for
              the words, ignoring case, outside tests). LASS is a bit of the
              hardening feature set and makes enhanced user-access separation
              required when set
              (`tarwin-security/Sources/TarwinSecurity/Hardening.swift:50`,
              `SecurityEnforcement.swift:132`), but `tarwin-arch-x64` neither
              decodes it nor sets the control bit, so nothing sets that bit of
              the set from a processor. APX is a loader target name only
              (`tarwin-loader/Sources/TarwinLoader/TargetClosure.swift:62`):
              no source decodes it from CPUID or saves the extended general
              registers.
              `X64OptionalProcessorFeatures` has three members (LA57, PKS,
              IBPB; `ProcessorFeatures.swift:11` to `:13`).
              At 11219 (AX-063, the change of 11199; read, the probe not run
              here) LA57 has the switch the entry above lacked:
              `x64PublishFiveLevelSwitch` and `x64EnterFiveLevelTranslation`
              (`tarwin-arch-x64/Sources/TarwinArchX64/PagingModeSwitch.swift:171`,
              `:219`) move the boot CPU from the loader's four-level mode to a
              five-level transition root through one identity-mapped page below
              4 GiB, refusing with nothing changed when the processor, paging
              state or shadow-stack state does not admit it.
              `tarwin-arch-x64/tests/FiveLevelPagingProbe/run.sh` runs the
              switch on QEMU at an image address four-level paging cannot
              translate, and the refusal where the CPU has no LA57. **Gap:**
              the operation is still mechanism only. Nothing outside the
              architecture package's tests names `x64PublishFiveLevelSwitch`
              or `x64EnterFiveLevelTranslation` (searched `tessera-packages/tarwin`
              and `tessera/build`), so no linked kernel performs the sequence;
              at 11199 the probe was in no entry of the host-suite
              registry; the change of 11263 registered it as
              `probe.x64.five-level-paging`. AX-063's own
              limit stands: a machine whose application processors start through
              the ACPI multiprocessor wakeup mailbox stays in the firmware's
              paging mode.
              At 12716 (AX-066, the change of 12716; `CPUStartTests` run here at
              12750, 5 passed) the x64 LASS gap above narrows. CPUID.(7,1).EAX
              bit 6 is decoded in the entry paths and CR4 bit 27 is armed only
              after execution is upper-half by construction: in the boot CPU's
              transition-root retirement and in the secondary high-half entry
              (`tarwin-arch-x64/Sources/TarwinArchX64Asm/Entry.S:583` to `:604`,
              `:944` to `:971`). The copied application-processor trampoline now
              publishes that high-half entry as a data word
              (`tarwin-arch-x64/Sources/TarwinArchX64/CPUStart.swift:118` to
              `:122`, `:256` to `:260`) because lower-half trampoline code cannot
              arm LASS for itself. **Gaps:** AX-066 states that positive LASS
              execution still waits for hardware; the architecture AP trampoline
              is not probe-booted as itself; and no linked-kernel composition was
              built here. FRED, TDX, SEV-SNP and the other feature gaps stand.
        """#)
            .docListItem(level: 3)
            .docAttribute("audit-list-level", "2")
            .docAttribute("audit-node-index", "31")
            .docAttribute("audit-node-source-lines", "12364-12415")

        DocMarkdown(#"""
        rv64. Used: Sv57 (`AddressSpaceID.swift`, `InitialState.swift`).
              **Gap:** Smmtt is decoded (`ProcessorFeatures.swift:235`) and
              used by nothing; "confidential-computing extensions" and "later
              profile extensions" have no source.
        """#)
            .docListItem(level: 3)
            .docAttribute("audit-list-level", "2")
            .docAttribute("audit-node-index", "32")
            .docAttribute("audit-node-source-lines", "12416-12419")

        DocMarkdown(#"""
        §5.1 ("except where section 12.8 allows otherwise"): section 12.8
            is load balancing and allows nothing about features; the rule
            meant is §12.6 rule 3 ("On systems whose cores differ in optional
            features, processes whose images use a feature present on only
            some cores are confined to those cores"). Corrected in the
            specification (see Corrections). The implementation side is where
            section 12's entry leaves it: the processor sets intersect the
            optional features (`commonOptionalFeatures`), and the per-CPU
            eligibility of §12.6 is the scheduler's `cpuEligible`
            (`tarwin-sched/Sources/TarwinSched/Placement.swift:35`).
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "33")
            .docAttribute("audit-node-source-lines", "12420-12429")

        DocMarkdown(#"""
        §5.2 ("A device not behind an IOMMU is never given to a driver"):
            found again (`HardwareDevice.group` is optional,
            `tarwin-device/Sources/TarwinDevice/HardwareRegistry.swift:59`;
            `assign` returns nil without one, `:603`). `TARWIN-D0001` is still
            constructed by no source: `deviceWithoutIommuCoverage` has a
            catalogue row and an observe site
            (`tarwin-trace/observe/Sources/TarwinObserveSites/Diagnostics.swift:39`)
            and nothing raises it.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "34")
            .docAttribute("audit-node-source-lines", "12430-12437")

        DocMarkdown(#"""
        §5.3 (`System.info`): the gap above is narrowed. The hosted kernel
            conforms to `SystemInfoContext`
            (`tessera/build/tarwin-hosted/Sources/TarwindKernel/DiagnosticsIntegration.swift:43`)
            and fills the six topics with what the host knows; by its own
            comment, device certification, attestation and the OS version are
            reported as zero. **Gap that stands:** no conformer in the linked
            kernel, and none that reads the hardware `tarboot` or the processor
            set admitted, so the facts a tier policy would read (CPU features,
            memory, storage) reach `System.info` on no target.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "35")
            .docAttribute("audit-node-source-lines", "12438-12446")

        DocMarkdown(#"""
        Status stays Partial.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "36")
            .docAttribute("audit-node-source-lines", "12447-12447")

        DocMarkdown(#"""
        Folded at 5363 (AH-051, the change of 5338; read, tests not run),
          §5.2 root of trust on the hosted machine: `HostedTPMWindow`
          (`tarwin-arch-hosted/Sources/TarwinArchHostedMachine/RootOfTrustWindow.swift:15`)
          is the hosted TPM's register window in the six member shapes of
          `tarwin-boot`'s `TPMFIFORegisters`, over the chip's bus or over a
          device mapping, so that `TPMFIFO`, the transport `tarboot` and the
          stage-0 kernel run on hardware, can run on the hosted chip. The
          package does not import `tarwin-boot`; its test declares the shape
          and runs a transport over it
          (`Tests/TarwinArchHostedMachineTests/RootOfTrustTests.swift:175`,
          `:629`). **Gap that stands:** no source outside the package and its
          tests names `HostedTPMWindow`, so the extension AH-051 describes
          ("an empty extension in a higher package") has not been written and
          no boot path measures into the hosted TPM.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "37")
            .docAttribute("audit-node-source-lines", "12448-12461")

        DocMarkdown(#"""
        Folded at 5495 (AH-052, the change of 5432; read, tests not run),
          §5.2 row "Random" ("A hardware entropy source (FEAT_RNG, RDSEED,
          Zkr, the TPM, or a SoC TRNG)") on the hosted machine:
          `hardwareRandomSeedWord(into:)`
          (`tarwin-arch-hosted/Sources/TarwinArchHostedMachine/HardwareEntropy.swift:77`)
          is one attempt at the CPU's entropy instruction, which stores a word
          or fails and leaves it; `installEntropySource` (`:46`) gives the
          machine a conditioner that can run dry (`entropyUnderflowCount`,
          `:118`) or no instruction, and `failEntropySource` (`:66`) removes
          it for good. Four tests
          (`Tests/TarwinArchHostedMachineTests/HardwareEntropyTests.swift`).
          **Gap (§5.2, "Random"), found while reading it:** the instruction
          has a port on each ISA, `armHardwareRandomWord` and
          `armHardwareRandomReseededWord`
          (`tarwin-arch-aarch64/Sources/TarwinArchAarch64/ArchitecturalPrimitives.swift:242`,
          `:253`), `x64HardwareRandomSeedWord` and `x64HardwareRandomWord`
          (`tarwin-arch-x64/Sources/TarwinArchX64/ArchitecturalPrimitives.swift:90`,
          `:104`) and `rv64HardwareEntropySample`
          (`tarwin-arch-rv64/Sources/TarwinArchRv64/HardwareEntropy.swift:39`),
          and none of the five, nor the hosted one, is called by any source
          of `tessera-packages/tarwin` or `tessera/build` outside its own
          package's tests. AH-052 says retry and fallback are left "to the
          composition"; no composition draws from the instruction, so a
          kernel's only entropy is the 64-byte seed of the boot information
          block (Appendix A.1, offset 96), and the admission of §5.2's row
          (`admitsPlatform`, above) is the one place the source is asked for.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "38")
            .docAttribute("audit-node-source-lines", "12463-12488")

        DocMarkdown(#"""
        Worked on for aarch64 (AA-065; `HardwareEntropyTests` run here, 18
          passed; `tests/EntropyProbe/run.sh` run here on QEMU, passed), §5.2
          Random: `armFillEntropy`
          (`tarwin-arch-aarch64/Sources/TarwinArchAarch64/HardwareEntropy.swift`)
          is the retry the gap above says nothing does, bounded in draws and
          health-tested, over RNDRRS (`ArmProcessorEntropy`) or a SoC TRNG
          behind the Arm TRNG firmware interface (`ArmFirmwareEntropy`,
          through the new `tarwin_aarch64_smccc_call`). **Still a gap:** no
          source of `tessera/build` calls it, so the linked kernel's only
          entropy remains the boot information block's seed; x64, rv64 and the
          hosted machine have no such fill.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "39")
            .docAttribute("audit-node-source-lines", "12490-12500")

        DocMarkdown(#"""
        Folded at 7724 (AH-060, the change of 7551; `FirmwareACPITests`
          run here, 11 passed), §5.2 Tables ("ACPI 6.4 or later on UEFI
          systems; device tree (specification 0.4 or later) otherwise"):
          `HostedMachine.acpiTables(_:at:configurationSpaces:)`
          (`tarwin-arch-hosted/Sources/TarwinArchHostedMachine/FirmwareACPI.swift:265`)
          writes the machine `firmwareTree` writes as ACPI tables: XSDT, a
          hardware-reduced FADT, MADT, GTDT, PPTT, SPCR for a 16550 or PL011
          console, MCFG, and a DSDT with one processor device per CPU carrying
          `_LPI` and one device per board device.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "40")
            .docAttribute("audit-node-source-lines", "12502-12510")

        DocMarkdown(#"""
        The tests read the tables back with a reader of their own
            (`ReadACPI`,
            `Tests/TarwinArchHostedMachineTests/FirmwareACPITests.swift`),
            written from ACPI 6.4 and independent of the writer. That shows
            the bytes are well formed; it is not a kernel reading them.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "41")
            .docAttribute("audit-node-source-lines", "12511-12515")

        DocMarkdown(#"""
        **Standing:** `acpiTables` has no caller outside its tests. No
            kernel package that reads ACPI (`tarboot`, `tarwin-boot`,
            `TarwinPowerACPI`) is run on these tables, and no hosted conformance run boots from
            them, so this closes nothing of the section's gaps. AH-060 states
            that operating points and thermal zones are not written.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "42")
            .docAttribute("audit-node-source-lines", "12516-12520")

        DocMarkdown(#"""
        Folded at 7912 (AH-061, the change of 7856; read, tests run), §5.2
          ("a SoC secure element implementing DICE, with monotonic counters
          and sealed storage"), §4.2 ("the SoC secure element's mailbox"),
          §6.4 rule 1 (DICE) and §6.5 rule 3 (the monotonic counter "held in
          the TPM's NV storage or the secure element"). The hosted machine
          can now have the part: `HostedSecureElement`
          (`tarwin-arch-hosted/Sources/TarwinArchHostedMachine/SecureElement.swift:127`),
          installed by `HostedResetDomain.installSecureElement` (`:613`) and
          reached through `HostedSecureElementMailbox` (`:636`).
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "43")
            .docAttribute("audit-node-source-lines", "12522-12530")

        DocMarkdown(#"""
        It keeps the compound device identifier inside the part and
            derives the next one from a measurement, closes derivation for
            the boot, keeps a public measurement chain, attests it to a nonce
            under a key the manufacturer can derive, keeps 64-bit counters
            that only go up, and seals bytes in a slot to one or two chains.
            Commands take time on the machine's counter; a reset before a
            command's time has passed means it never happened. Counters and
            slots outlive every machine of the domain; a soft reboot restarts
            nothing.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "44")
            .docAttribute("audit-node-source-lines", "12531-12539")

        DocMarkdown(#"""
        Run here: `SecureElementTests` (15 passed). Its benchmark is
            `testSecureElementCommandsDoNotGrowWithWhatThePartHolds`
            (`Tests/TarwinArchHostedMachineTests/Benchmarks.swift:1936`).
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "45")
            .docAttribute("audit-node-source-lines", "12540-12542")

        DocMarkdown(#"""
        Not in the specification, chosen by AH-061 and recorded here: the
            mailbox's registers and commands, symmetric attestation with no
            certificate chain, and sealing to two chains. The specification
            names the part and none of its interface; no contradiction was
            found. `tarwin-security`'s `DiceAttestation.swift` builds a
            certificate chain, which this part does not produce: the two are
            different readings of "attestation" on a DICE platform and
            nothing joins them yet.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "46")
            .docAttribute("audit-node-source-lines", "12543-12550")

        DocMarkdown(#"""
        **Standing:** the only code that speaks to the mailbox is the
            test's own `SecureElementKernel`
            (`Tests/TarwinArchHostedMachineTests/SecureElementTests.swift:9`).
            No kernel package has a mailbox driver, so the §4.2 gap above
            ("there is no mailbox driver behind either") stands, and
            `tarboot`'s SoC entry still accepts a TPM 2.0 only
            (`tarboot/soc/Boot.swift:198`, "no TPM 2.0 root of trust"). What
            changed is that a part a hosted kernel would speak to now exists.
            It changes no status.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "47")
            .docAttribute("audit-node-source-lines", "12551-12559")

        DocMarkdown(#"""
        Folded at 9959 (AX-061; read; `EagerAPXStateTests` run here, 5
          passed), §5.1's x64 row ("Used when present": APX). The finding of
          5363 above, "APX is a loader target name only ... no source decodes
          it from CPUID or saves the extended general registers", no longer
          holds of the package: `X64APXMachineEvidence`
          (`tarwin-arch-x64/Sources/TarwinArchX64/EagerAPXState.swift:22`)
          judges the two CPUID facts, `x64XCR0APXMachineValue` (`:52`) adds
          XCR0 bit 19 and refuses a value with an MPX component,
          `X64APXStorageLayout` (`:67`) sizes the XSAVE image with component
          19 (and the AVX-512 components where the machine has them), and
          `switchX64MachineContextAPX` and its between-jobs form (`:231`,
          `:251`) move R16 to R31 with the vector state at a context switch;
          the assembly accepts exactly the two masks with APX beside the
          AVX-512 one (`Sources/TarwinArchX64Asm/Entry.S:845` to `:847`,
          checked by `tests/check-entry-assembly.sh:224`). A stopped thread's
          registers are read and set through `register(_:in:)` and
          `setRegister(_:to:in:)` (`:147`, `:162`). **Gaps that stand:** the
          evidence takes its two words from its caller and no source reads
          them from a processor (`X64OptionalProcessorFeatures` still has
          three members and APX is not one); no source outside the file and
          its tests names any of these symbols, so no kernel enables APX, and
          the debugger and the crash report do not reach R16 to R31; nothing
          has run on a processor or an emulator that has APX (AX-061: "No
          emulator available to the package's probes implements APX").
          Section 12.10 rule 3 names SVE, SME and AMX as the state that is
          lazy, and APX is not among them, which the eager image answers;
          the trap frame holds none of the sixteen registers,
          which is sound only while every kernel image is built without APX
          (AX-061 point 2), and nothing checks that of an image.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "48")
            .docAttribute("audit-node-source-lines", "12561-12589")

        DocMarkdown(#"""
        Read at 9959 (AA-065; `HardwareEntropyTests` run here, 17
          passed; the probe not run): the entry "Worked on for aarch64"
          above, written by the change itself, was compared with its sources
          and stands. `armFillEntropy`, `ArmProcessorEntropy`,
          `ArmFirmwareEntropy` and `armEntropySourceKind` are in
          `tarwin-arch-aarch64/Sources/TarwinArchAarch64/HardwareEntropy.swift`,
          `tarwin_aarch64_smccc_call` in the package's `Entry.S`, and the
          probe is registered (`conformance/Sources/HostSuites/Registry.swift:1009`,
          `platform-tests.sh:18`). Its gap is as it says: no source outside
          the package's tests and probe calls the fill.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "49")
            .docAttribute("audit-node-source-lines", "12590-12599")

        DocMarkdown(#"""
        Folded at 11326 (AH-075, the change of 11275; read, tests not run),
          §5.2's protected root on the hosted machine.
          `TarwinArchHostedBoot`
          (`tarwin-arch-hosted/kernel-ports/Sources/TarwinArchHostedBoot/RootOfTrustWindow.swift`)
          makes the hosted TPM window tarwin-boot's `TPMFIFORegisters`, and
          `HostedTPMFIFOTests` drive the real FIFO transport with a PCR-read
          command and with tarwin-boot's malformed-command refusal. This
          replaces part of the earlier "driven only by its tests" evidence for
          the model: the generic transport now runs against it on the host.
          Nothing boots through it, no boot path measures into the hosted TPM,
          and the target-root gaps stand.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "50")
            .docAttribute("audit-node-source-lines", "12601-12611")

        DocMarkdown(#"""
        Folded at 11387 (AH-077, the change of 11383; read, tests not run),
          §5.2's entropy row on the hosted machine. `hostedFillEntropyWords`
          (`tarwin-arch-hosted/Sources/TarwinArchHostedMachine/HardwareEntropy.swift:101`)
          is the same bounded all-or-zero fill shape as the aarch64 port: the draw
          budget counts successful and failed attempts, `busy` may be retried,
          a repeated word latches the SP 800-90B repetition-test failure, and a
          starved or failed fill erases every word. `HostedMachineEntropy` (`:243`)
          adapts the machine's entropy instruction, failing closed with no
          instruction, a health-failed source or a draw made off a CPU; the tests
          and `testEntropyFillCostDoesNotGrowWithHistory` are its evidence.
          **Gap:** the grep of `tarwin/` finds no user outside the package's own
          tests and benchmark, so no kernel composition draws a seed through it;
          this is host-machine mechanism only. The target hardware admission and
          composition gaps stand.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "51")
            .docAttribute("audit-node-source-lines", "12613-12626")

        DocMarkdown(#"""
        Folded at 12129 (BO-088, the change of 12077; read, tests not run),
          §5.1's x64 acceleration rows with §6's boot-time admission. tarboot's
          no-allocation x64 decoder now recognizes the complete AVX-512 closure
          of the `x64.v4` publication target: the five instruction bits of
          CPUID leaf 7 subleaf 0 and the three XSAVE state bits of leaf 0xd
          (`tarboot/Sources/Tarboot/X64ProcessorAdmission.swift:119` to `:132`).
          The boot feature writer emits the five canonical feature names only
          for that complete closure (`BootLoader/BaselineFeatureSet.swift:157`
          to `:167`, `:303` to `:353`), and the x64 UEFI application sizes and
          fills the admitted evidence through the same primitive. **Gaps:**
          AVX10, APX, AMX and LA57 remain refused because the fixed 36-word
          snapshot does not capture their leaves; the target admission is
          host-test evidence, with no target boot run here. The heterogeneous
          core and composition gaps of the section stand.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "52")
            .docAttribute("audit-node-source-lines", "12628-12641")

        DocMarkdown(#"""
        Folded at 12537 (IM-044, the change of 12471; read, no image run),
          §5.1's rule "features count as present only if every core has them".
          The linked kernel now starts secondary processors before establishing
          its heap: each aarch64 processor publishes its own optional-feature
          and address-width evidence before coming online
          (`tessera/build/tarwin-kernel/Sources/TarwinKernel/ArchAarch64.swift:760`),
          and `archPrepareMemoryTagging` intersects the optional words and takes
          the narrowest ASID and physical-address widths only after every
          processor has published (`:819` to `:842`). This closes the boot
          processor's-evidence-only defect for the aarch64 composition's MTE
          decision in the sources. x64 and rv64 still have no equivalent machine
          evidence (`ArchX64.swift:537` to `:541`, `ArchRv64.swift:769` to
          `:771` answer success without reading anything), and x64 still starts
          only its boot processor. **Gaps:** this is composition code read here,
          not an image boot or an MTE machine run; QEMU on this machine is 6.2
          while the boot harness now requires 8.1 (QE-019), so the path was not
          executed.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "53")
            .docAttribute("audit-node-source-lines", "12643-12659")

        DocMarkdown(#"""
        Folded at 13157 (AX-068, the change of 13157; read, tests not run),
          §5.2's hardware entropy source on x64. `x64FillEntropy`
          (`tarwin-arch-x64/Sources/TarwinArchX64/HardwareEntropy.swift:87`)
          performs a bounded number of RDSEED draws through `X64ProcessorEntropy`
          (`:133`), answers `filled`, transiently `starved` or permanently
          `failed`, zeroes partial output, and applies the SP 800-90B repetition
          count health test across fills; RDRAND is deliberately not a seed
          substitute (`:4` to `:21`, `:129` to `:143`). This gives x64 a
          package-level entropy fill for the fresh entropy §7.6 and §13.9 need.
          **Gap:** no source outside the package's tests calls `x64FillEntropy`
          or constructs `X64ProcessorEntropy` (searched at 13194), so the x64
          kernel's boot and mapping randomness still have no
          composed hardware entropy fill. Status unchanged.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "54")
            .docAttribute("audit-node-source-lines", "12661-12673")

        DocMarkdown(#"""
        Folded at 13247 (AR-068, the change of 13247; read, tests and probe not
          run), §5.2's hardware entropy source on rv64. `rv64FillEntropy`
          (`tarwin-arch-rv64/Sources/TarwinArchRv64/HardwareEntropy.swift:95` to
          `:146`) packs four ES16 samples of the Zkr `seed` CSR into each word in a
          fixed order within a bounded draw count, treats BIST and WAIT as temporary
          starvation, latches DEAD or malformed evidence as failure, zeroes every
          output word unless the fill completed, and applies the SP 800-90B
          repetition-count test across assembled words. `Rv64ProcessorEntropy`
          (`:164` to `:173`) is constructible only with evidence of Zkr on every
          CPU and supervisor access delegated. `tests/EntropyProbe/run.sh` is the
          registered QEMU boundary for the raw CSR primitive. **Gap:** searched at
          13327, no production caller uses `rv64FillEntropy` or constructs
          `Rv64ProcessorEntropy`; the package tests exercise the fill and the probe
          the raw CSR boundary. rv64 boot and mapping randomness still have no
          composed entropy fill. Status unchanged.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "55")
            .docAttribute("audit-node-source-lines", "12675-12689")
    }
}
