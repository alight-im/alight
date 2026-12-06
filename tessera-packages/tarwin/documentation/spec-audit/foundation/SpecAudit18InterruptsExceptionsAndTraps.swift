import DocKit

/// Specification audit for §18, Interrupts, exceptions and traps. Status: Partial.
///
/// Converted at full fidelity from `tessera-packages/tarwin/docs/spec-audit.md` lines 21645–22336.
/// The markdown original remains canonical until the DocKit pipeline renders this tree end-to-end.
@DocPage(title: "§18 Interrupts, exceptions and traps — Partial", path: "tarwin/spec-audit/foundation/18-interrupts-exceptions-and-traps")
enum SpecAudit18InterruptsExceptionsAndTraps {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Status: Partial")
            .docAttribute("audit-status", "partial")

        DocText(#"""
        This page preserves every requirement audit, mechanism, partial-mechanism and gap assessment, evidence citation and unresolved gap from the markdown ledger. The original audit-entry order, hard-wrapped evidence lines and list nesting are preserved. Ledger prose is carried in DocKit markdown nodes, so inline code spans, emphasis and links remain exact markdown rather than being flattened or stripped. Markdown list markers are represented as typed DocKit list levels rather than substitute visible glyphs. A parent bullet continuation that resumes after nested rows is a separate unlisted node whose zero-based parent level is carried in `audit-continuation-level` metadata; its minimum continuation indentation is structural and removed, while every other continuation indentation remains exact. Every payload node carries one-based `audit-node-index` and exact `audit-node-source-lines` provenance metadata. Source span: `tessera-packages/tarwin/docs/spec-audit.md` lines 21645–22336. The markdown original remains canonical until the DocKit pipeline renders this tree end-to-end; this conversion does not delete or rewrite it.
        """#)
            .docAttribute("audit-source-path", "tessera-packages/tarwin/docs/spec-audit.md")
            .docAttribute("audit-source-lines", "21645-22336")
            .docAttribute("audit-source-sha256", "e744b395de947d8a6d2fa6187e306f4c36075b93cbb603d0a222ab37de71c3c7")

        DocText("Requirement and evidence ledger").docHeading(1).tocID("requirement-and-evidence-ledger")

        DocMarkdown(#"""
        Folded at 17343 (the change of 17343; read, not run), §18.1 and §18.2.
          x64 wired interrupts now have architectural IOAPIC routing mechanism:
          firmware pin polarity and trigger are preserved, direct and interrupt-
          remappable redirection formats remain distinct, the remappable form names
          its VT-d entry rather than copying vector or destination facts into the
          IOAPIC dword, and live indirect-register programming writes the low dword
          masked, then the high dword, then the final low dword so a half-updated
          route is never unmasked. Readback ignores only the architecturally live
          delivery and remote-IRR bits; masking and direct EOIs are separately
          validated. The QEMU COM1 probe uses the direct form because it owns no
          remapping unit and proves masked non-delivery, later edge delivery through
          the production interrupt-entry frame, mask-in-handler behavior and a second
          independent delivery. The probe script is present but not wired into the
          root platform gate in this interval; no physical IOAPIC or VT-d routing
          acceptance is claimed. No status change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "1")
            .docAttribute("audit-node-source-lines", "21647-21661")

        DocMarkdown(#"""
        Folded at 16204 (the change of 16203; read, not run), §18.4. The x64 FRED
          integration preserves architectural event evidence independently of later
          control- or debug-register mutation and refuses half-enabled configuration
          when the entry address, canonical stack or MSR readback is wrong. Legacy
          IDT/SYSCALL evidence remains separate, and no physical FRED machine or full
          nested-event conformance claim is made. No status change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "2")
            .docAttribute("audit-node-source-lines", "21663-21668")

        DocMarkdown(#"""
        Folded at 16161 (the change of 16155; read, not run), §18. The hosted
          architecture now composes exception lifecycle through termination instead of
          treating exception delivery as an isolated report: the hosted probe can
          enter, observe and end a faulting execution with the same state transitions a
          kernel composition must preserve. This is hosted mechanism evidence only; the
          real interrupt controllers, trap admission and target exception suites of the
          section remain incomplete. No status change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "3")
            .docAttribute("audit-node-source-lines", "21670-21676")

        DocMarkdown(#"""
        Folded at 15365 (the change of 15321, AA-085; read, not run), §18.3.
          Stage-one aarch64 invalidation now distinguishes ASID-tagged user
          operations from all-ASID VAA/RVAA forms needed by global kernel-half
          translations, validates canonical input halves and ASID width, and the
          assembly primitive dispatches the new single-page and FEAT_TLBIRANGE
          selectors (`tarwin-arch-aarch64/Sources/TarwinArchAarch64/Invalidation.swift:1`
          to `:43`, `:56` to `:108`; `tarwin-arch-aarch64/Sources/TarwinArchAarch64Asm/Entry.S:2600`
          to `:2666`). Live table edits choose the broader exact flush when a
          global translation is involved (`LiveTableEdit.swift:103` to `:173`).
          Cross-core shootdown coordination remains composition work; the audit
          did not run the claimed target probe. No status change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "4")
            .docAttribute("audit-node-source-lines", "21678-21688")

        DocMarkdown(#"""
        Folded at 15225 (the changes of 15178 and 15214; read, not run),
          §18.3. aarch64 stage-two invalidation now has leaf-exact single-page
          forms and FEAT_TLBIRANGE range forms beside all-level and VM-context
          forms. The range operand is width-validated, distinguishes the non-LPA2
          and LPA2 base encodings, refuses unencodable bases, and the fixed-storage
          plan decomposes exactly the requested interval, falling back to single
          pages at feature or alignment boundaries and never rounding outside it
          (`tarwin-arch-aarch64/Sources/TarwinArchAarch64/StageTwoInvalidation.swift:16`
          to `:26`, `:69` to `:104`, `:116` to `:214`). The target probe and
          assembly-shape check are claimed by the change but were not rerun here.
          This is architecture mechanism; the hypervisor composition still owns
          VMID selection and cross-core shootdown (`:222` to `:227`). rv64's new
          annotation (§8) makes the exception dispatch's any-context contract
          visible to the profile checker but changes no behavior. No status
          change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "5")
            .docAttribute("audit-node-source-lines", "21691-21705")

        DocMarkdown(#"""
        Folded at 14948 (the change of 14913; read, not run): the kernel call
          context's exception space
          (`tarwin-syscall/providers/Sources/TarwinCallKernel/ExceptionSpace.swift`)
          was corrected in its kernel-context discipline. Read at title and path
          only in this round; the entry is refined when section 18 is next
          re-read. No status change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "6")
            .docAttribute("audit-node-source-lines", "21707-21712")

        DocMarkdown(#"""
        Folded at 13568 (the change of 13382, AA-075; read, not run), §18.1's
          GICv4.1 direct-injection requirement. `tarwin-arch-aarch64` now owns the
          architectural encodings and width checks for VMAPP map/unmap, VMAPTI,
          VMOVI, VMOVP, VSYNC, VINVALL, virtual redistributor invalidate registers
          and the resident/non-resident states of `GICR_VPENDBASER`
          (`GICv3ITS.swift:351` onward), including target-form validation against
          the ITS's PTA evidence and vPE width checks. vPE allocation, command-queue
          serialization, multi-ITS membership, table memory and vCPU residency
          remain composition policy with no production caller. No status change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "7")
            .docAttribute("audit-node-source-lines", "21715-21723")

        DocMarkdown(#"""
        Folded at 13072 (AX-067 and AA-073, the changes of 13009 and 13057;
          read, not run). x64 FRED now has an architectural representation before
          any entry-path switch-over: CR4.FRED and the FRED MSRs, the CS and
          SS/event-information words, the eight-quadword frame layout and a
          fail-closed decoder in `tarwin-arch-x64/Sources/TarwinArchX64/Fred.swift`.
          The decoder rejects reserved bits and event types, inconsistent NMI
          duplication, a nested double fault and instruction lengths the event
          kind cannot carry. **Gap:** no interrupt or exception entry uses FRED
          yet. On aarch64, `ArmGICv41DirectInjectionCapabilities`
          (`tarwin-arch-aarch64/Sources/TarwinArchAarch64/GICv3ITS.swift:83`)
          admits direct injection only when ITS virtual-LPI/VMAPP evidence and
          every redistributor's virtual-LPI/RVPEID evidence agree, with
          GICD_TYPER2's vPE width decoded fail-closed and VMOVP reported as the
          movement-serialization fact. **Gap:** this is capability evidence only;
          vPE allocation, command serialization, table placement, vCPU residency
          and direct injection itself remain uncomposed, and QEMU here still does
          not model it.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "8")
            .docAttribute("audit-node-source-lines", "21725-21741")

        DocMarkdown(#"""
        §18.1: pseudo-NMI plan
          `tarwin-arch-aarch64/Sources/TarwinArchAarch64/GICPriority.swift:63`; x64
          remapped messages `tarwin-arch-x64/Sources/TarwinArchX64/InterruptControllers.swift:177`.
          On aarch64 `tarwin-arch-aarch64/tests/PreemptionProbe/run.sh` programs
          QEMU's GICv3 and the EL2 timer with the package's Swift code and takes
          timer interrupts through it; a kcore interrupt-masking spin lock over the
          priority mask holds a due interrupt off for its critical section.
          `tarwin-arch-aarch64/tests/LPIProbe/run.sh` programs QEMU's ITS and LPI
          tables through `ArmGICRedistributorMMIO.enableLPIs` and
          `ArmGICITSCommandQueue` (AA-049) and takes ITS-translated events as LPIs:
          delivered, held by the interrupt mask, disabled, cleared and unmapped. To
          verify: a device raising its own MSI through GITS_TRANSLATER, and GICv4.1
          direct injection, which QEMU 6.2 does not model.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "9")
            .docAttribute("audit-node-source-lines", "21742-21754")

        DocMarkdown(#"""
        §18.2 rule 1: the acknowledge-and-mask, post, complete-and-unmask state
          machine is `tarwin-device/Sources/TarwinDevice/Interrupt.swift:13`
          (`DriverInterrupt.deliver`, `complete`, `revoke`), bound to a port in
          `PortInterrupt.swift` and reached from `Interrupt.complete` through
          `InterruptCall.swift:44`. Rule 3: MSI and MSI-X inventory and per-slot
          vector allocation `MessageSignaledInterrupts.swift` (`MsiXVectorAllocator`),
          programming `MsiProgramming.swift`, `MsiXProgramming.swift`; the
          allocation call `Interrupts.swift:225` (`SlotAllocateVectorsQuery`).
          **Gap, read at 2449:** routing "to the CPUs on which the driver's threads
          run" and the IOMMU remapping are obligations the call places on an
          `allocate` closure its context supplies; no source implements that
          closure, and `InterruptsCallContext`, `InterruptCallContext`,
          `MsiConfigPlatform` and `MsiXTablePlatform` have conformers only in host
          tests and the virtio qtest tool. No architecture interrupt handler calls
          `DriverInterrupt.deliver`. Rule 2 (5 µs wake-up latency) is unmeasured.
          At 2474 the hosted machine models rule 3 (AH-021):
          `allocateMessageVectors(slot:count:target:)`, `signalMessage` and
          `routeMessageVector`
          (`tarwin-arch-hosted/Sources/TarwinArchHostedMachine/MessageVectors.swift:50`,
          `:121`, `:133`) allocate per device slot, route to a CPU, and refuse
          a message from a slot that does not hold the vector, the hosted form of
          remapping. **Gap:** none of them is called outside `tarwin-arch-hosted`,
          so it is not yet the `allocate` closure above.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "10")
            .docAttribute("audit-node-source-lines", "21755-21777")

        DocMarkdown(#"""
        §18.3: `tarwin-arch-x64/Sources/TarwinArchX64Asm/Entry.S:1444`,
          `tarwin-arch-aarch64/Sources/TarwinArchAarch64/Invalidation.swift`.
          Address-space identifiers come from kcore
          `kcore/Sources/KCore/ContextIDGenerations.swift` (KC-025): generations, a
          lock-free switch while an address space keeps its identifier, and one
          local flush per CPU when a generation ends. aarch64 binds it in
          `tarwin-arch-aarch64/Sources/TarwinArchAarch64/AddressSpaceID.swift`
          (`armAssignASID`, the scheduler form of `switchArmUserRoot`; AA-050), and
          `tarwin-arch-aarch64/tests/LiveTranslationProbe/run.sh` switches two roots
          under distinct ASIDs and across a generation change on QEMU. x64 binds
          it in `tarwin-arch-x64/Sources/TarwinArchX64/AddressSpaceID.swift`
          (`switchX64UserRoot`, `X64TranslationEpoch`, `X64ProcessorPCIDs`; AX-051)
          and rv64 in `tarwin-arch-rv64/Sources/TarwinArchRv64/AddressSpaceID.swift`
          (`switchRv64UserRoot`, `switchRv64UserRootUntagged`, `rv64ProbeASIDBits`;
          AR-055). Neither can invalidate on another CPU without an IPI, so a
          per-address-space epoch makes a CPU that was not sent an edit drop the
          identifier when it next installs it. Each port's
          `tests/LiveTranslationProbe/run.sh` runs the switches on QEMU; the x64
          one also on the host CPU under KVM where that exists, since QEMU 6.2's
          emulated CPU has no PCIDs. Gap: no scheduler calls any of the three
          switches, and nothing yet advances an epoch or acknowledges one from the
          tarwin-mm revocation path.
          Remote function calls queue in kcore
          `kcore/Sources/KCore/RemoteCall.swift` (KC-024). On aarch64
          `tarwin-arch-aarch64/tests/IPIProbe/run.sh` sends reschedule, remote-call
          and stop IPIs between two QEMU CPUs through
          `ArmGICRedistributorMMIO.installKernelIPIs` and `armSendKernelIPI`
          (AA-048): stop is delivered while the target masks ordinary interrupts
          and the stopped CPU is then off. On x64
          `tarwin-arch-x64/tests/IPIProbe/run.sh` does the same between two QEMU
          CPUs through `x64SendKernelIPI` and `x64BroadcastStop` (AX-050): stop is
          an NMI and arrives while the target has interrupts off. On rv64
          `tarwin-arch-rv64/tests/IPIProbe/run.sh` does the same between two QEMU
          harts through `rvSendKernelIPI`, `rvClaimExternalInterrupt` and
          `Rv64OrdinaryInterruptMask` (AR-054), on interrupt files its firmware
          performs: stop arrives while the target holds every other interrupt
          back, and the hart, started through `tarwin_rv64_secondary_entry`, is
          then stopped in firmware. To verify: the scheduler and the
          shootdown path posting to these queues in a linked kernel.
          `tarwin-arch-aarch64/tests/ShootdownProbe/run.sh` proves the broadcast
          on two QEMU CPUs that entered one address space under one ASID from the
          generation allocator (decision AA-055): CPU 0 edits a leaf, and CPU 1,
          asked through a mailbox, reads the address. After a local `tlbi vale1`
          CPU 1 still reads the old frame, which is the control; after the
          `ArmLiveEditSequence` or an `ArmTlbiInvalidationPlan` alone (single page,
          and the range form where ID_AA64ISAR0_EL1 reports it) CPU 1 reads the new
          frame, takes a permission fault on a page made read-only that it had just
          written, and a translation fault on a page unmapped.
          x64 has no broadcast instruction on most CPUs:
          `tarwin-arch-x64/Sources/TarwinArchX64/Shootdown.swift` (AX-055) runs
          an invalidation on one CPU by what it has installed (`x64RunShootdown`)
          and sends it to another as a kcore remote call (`x64SendShootdown`,
          `x64ServeShootdown`), with `x64BroadcastShootdown` for INVLPGB.
          `tarwin-arch-x64/tests/ShootdownProbe/run.sh` proves the IPI form on two
          QEMU CPUs, emulated and the host's under KVM: the same control and edits
          as on aarch64, and with PCIDs an edit of an address space the other CPU
          has left, with and without INVPCID. Gap: INVLPGB is not executed
          anywhere, and nothing in a linked kernel sends a shootdown.
          rv64 has no broadcast instruction at all: its fences, SINVAL.VMA
          included, reach the hart that executes them.
          `tarwin-arch-rv64/Sources/TarwinArchRv64/Shootdown.swift` (AR-064) runs
          an invalidation on one hart (`rv64RunShootdown`) and sends it to another
          as a kcore remote call (`rv64SendShootdown`, `rv64ServeShootdown`).
          `tarwin-arch-rv64/tests/ShootdownProbe/run.sh` proves it on two QEMU
          harts: the same control and edits, and an edit of an address space the
          other hart has left, with SFENCE.VMA and, on a QEMU with Svinval, with
          SINVAL.VMA. Gap: nothing in a linked kernel sends a shootdown.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "11")
            .docAttribute("audit-node-source-lines", "21778-21844")

        DocMarkdown(#"""
        §18.5: page retirement `tarwin-mm/Sources/TarwinMM/PageHealth.swift:4`.
          Error classification per architecture
          `tarwin-arch-aarch64/Sources/TarwinArchAarch64/RAS.swift:250`,
          `tarwin-arch-x64/Sources/TarwinArchX64/CorrectedMemory.swift:71`,
          `tarwin-arch-rv64/Sources/TarwinArchRv64/MemoryError.swift:7`; each and
          `PageHealth.swift:75` end in a `terminateUserMappings` disposition.
          The specification was corrected at 2443 (TW-027): such a process reports
          `Crashed` and its crash report carries the cause `MemoryError` and the
          retired page, since neither the kernel's `ExitReason`
          (`tarwin-object/Sources/TarwinObject/ProcessExecution.swift:3`) nor
          LibTessera's `ProcessInfo.TerminationReason`
          (`libtessera/Sources/LibTesseraNative/Processes.swift:73`) has another
          value. **Gap:** nothing consumes `terminateUserMappings` to end a process
          or to write that crash report.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "12")
            .docAttribute("audit-node-source-lines", "21845-21858")

        DocMarkdown(#"""
        At 2460: the hosted machine has §18.4 and §18.5 as a machine model:
          `takeException`
          (`tarwin-arch-hosted/Sources/TarwinArchHostedMachine/Exceptions.swift:170`)
          saves and restores the interrupt mask around the kernel's handler and
          gives it a disposition (`hostedExceptionDisposition`, `:65`);
          `injectMemoryError`, `resolveMemoryError` and `retirePage`
          (`MemoryErrors.swift:362`, `:418`, `:433`) report an error in a host
          page, decide count, retire, terminate the mappers or panic from who
          holds the page, and unmap it. Tests:
          `tarwin-arch-hosted/Tests/TarwinArchHostedMachineTests/ExceptionAndMemoryErrorTests.swift`.
          **Gap:** no source outside `tarwin-arch-hosted` calls any of the four;
          the hosted kernel (`tessera/build/tarwin-hosted`) installs no exception
          handler and resolves no memory error, so the gap above stands there too.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "13")
            .docAttribute("audit-node-source-lines", "21859-21871")

        DocMarkdown(#"""
        §18.2 rule 1 has run against one emulated interrupt controller:
          `device.interrupts` (`conformance/check-devices-guest.sh`, aarch64) binds
          two `edu` devices' wired lines of QEMU's GICv3 through
          `DeviceSlot.interrupts`, `BoundDriverInterrupt` and `Interrupt.complete`,
          and shows mask-before-post, no redelivery until completion, refire after
          it, and revocation. **Gap:** the guest polls the interrupt interface; no
          kernel image takes the exception and wakes a driver thread, so rule 2 is
          unmeasured, and no message-signalled interrupt has been delivered to a
          driver on a target.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "14")
            .docAttribute("audit-node-source-lines", "21872-21880")

        DocMarkdown(#"""
        At 2594 (AH-030, landed at 2585), §18.3: the hosted port has translation
          hardware that a kernel must invalidate itself. A `HostedTranslationUnit`
          (`tarwin-arch-hosted/Sources/TarwinArchHostedMachine/KernelTranslation.swift:98`)
          caches per CPU by identifier and page and drops nothing until
          `invalidateLocal` (`:222`), `invalidateBroadcast` (`:251`, absent on a
          unit made without it, the case where "IPIs otherwise" applies) or a
          flushing `install` (`:196`); `staleTranslationCount` (`:358`) is what a
          test of a shootdown asserts on. Its tests run kcore's
          `ContextIDGenerations` over a unit with few identifiers
          (`Tests/TarwinArchHostedMachineTests/KernelTranslationTests.swift:229`).
          **Gap:** no source outside `tarwin-arch-hosted` uses the unit (searched
          for `HostedTranslationUnit`): the hosted kernel still runs on
          `HostedAddressSpace`, which invalidates for its caller (AH-010), so
          `tarwin-mm`'s revocation path has run against no translation cache
          that can go stale, hosted or real, and the gap above (no scheduler
          calls a switch, nothing advances or acknowledges an epoch) stands.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "15")
            .docAttribute("audit-node-source-lines", "21881-21896")

        DocMarkdown(#"""
        Re-read clause by clause, caller by caller, at 2750 (every search below
          is over the sources, not the tests, of `tessera-packages/tarwin` and
          `tessera-packages/tessera/build`). What the earlier entries did not say:
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "16")
            .docAttribute("audit-node-source-lines", "21898-21900")

        DocMarkdown(#"""
        §18.1, x64 row ("Interrupt remapping is mandatory: devices cannot
            target arbitrary vectors") and §18.2 rule 3 ("remapped by the IOMMU").
            **Gap: no IOMMU backend remaps interrupts.** The encodings exist in the
            architecture package: the remappable IOAPIC entry, the VT-d
            interrupt-remapping table entry and its writer
            (`tarwin-arch-x64/Sources/TarwinArchX64/InterruptControllers.swift:191`,
            `:216`, `:276`, `x64WriteInterruptRemappingEntry`). The writer has no
            caller outside its own file (its header: "interrupt-remapping
            invalidation and CPU placement remain composition work"), and none of
            `tarwin-device/Sources/TarwinDevice/Vtd.swift`, `VtdScalable.swift`,
            `AmdVi.swift`, `AmdViShared.swift` or `RiscvIommu.swift` installs an
            interrupt-remapping table, a device-table interrupt table or MSI page
            tables (searched for `IRTA`, `interruptRemap`, `IntTab`, `msi`; the
            start of each VT-d unit takes over no interrupt remapping firmware
            left, `Vtd.swift:183` and `VtdScalable.swift:147`, and installs none;
            §19.4 already records it for AMD-Vi). The
            admission rule that every device be interrupt-remapped is
            `tarwin-security/Sources/TarwinSecurity/IommuSecurity.swift:46`, a
            predicate over a flag its caller supplies. On aarch64 the equivalent
            is the ITS device and collection tables (AA-049, above).
            **At 7774 (DV-112):** the VT-d backend now has the table:
            `VtdInterruptRemapping`
            (`tarwin-device/Sources/TarwinDevice/VtdInterrupts.swift`) starts
            remapping for x2APIC destinations over a cleared table, installs
            source-verified entries, retargets and retires them through the
            invalidation queue and gives the remappable message to program;
            `VtdInterruptTests` (14 run here, passed) hold it to an independent
            model of the unit's request handling. **Gaps that stand:** nothing
            outside the tests calls it (no x64 `DeviceInterruptHardware` exists,
            and `x64WriteInterruptRemappingEntry` still has no caller), AMD-Vi
            and the RISC-V IOMMU install no interrupt tables, and nothing has
            run against an emulated or physical unit.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "17")
            .docAttribute("audit-node-source-lines", "21901-21932")

        DocMarkdown(#"""
        §18.1, rv64 row: the IMSIC interrupt-file and APLIC register model is
            `tarwin-arch-rv64/Sources/TarwinArchRv64/AIA.swift` (`RvIMSIC`, `:5`;
            `RvAPLICRegister`, `:113`; MSI delivery mode `RvAPLICDomainConfig`,
            `:161`), and a wired source delivered as an MSI is
            `WiredMSI.swift:4` (`RvWiredMSI`). **Gap:** `RvWiredMSI` is named by
            no other source, so no wired interrupt is routed through an APLIC by
            anything but its tests; the interrupt files are driven on a target
            only by the IPI probe (AR-054, below).
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "18")
            .docAttribute("audit-node-source-lines", "21933-21940")

        DocMarkdown(#"""
        §18.1, aarch64 row ("pseudo-NMI for the watchdog and profiling"):
            `ArmGICCPUInterface.initializeForTarwin(policy:)`
            (`tarwin-arch-aarch64/Sources/TarwinArchAarch64/ArchitecturalPrimitives.swift:581`)
            is called by the on-target probes only (`tests/IPIProbe`, `LPIProbe`,
            `PreemptionProbe`, the two `tarwin-sched` aarch64 scheduling probes);
            `tessera/build/tarwin-kernel` enables no interrupt source
            (`Sources/TarwinKernel/ArchAarch64.swift:217`), so neither the
            watchdog (§30.2) nor a profiling interrupt (§28.3) is delivered as a
            pseudo-NMI in the linked kernel. GICv4.1 is on the hypervisor's side
            (`tarwin-hv/Sources/TarwinHV/GICv4.swift`, see §23).
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "19")
            .docAttribute("audit-node-source-lines", "21941-21950")

        DocMarkdown(#"""
        §18.3 ("`invlpgb` and `tlbsync` on x64 CPUs that support them,
            `sinval.vma` with Svinval on rv64"): x64 operands and execution
            `tarwin-arch-x64/Sources/TarwinArchX64/Invalidation.swift:68`,
            `ArchitecturalPrimitives.swift:291`, `:295` over
            `TarwinArchX64Asm/Entry.S:1988`, `:1997` (the `Entry.S:1444` cited
            above was the line at 2180); rv64
            `tarwin-arch-rv64/Sources/TarwinArchRv64/ArchitecturalPrimitives.swift:287`
            (`invalidateRv64LeafTranslation`: `sinval.vma` for a leaf,
            `sfence.vma` for a whole address space, which Svinval does not cover,
            `:203`). **Gap, unchanged:** the three live-edit sequences
            (`ArmLiveEditSequence`, `X64LiveEditSequence`, `RvLiveEditSequence`,
            each port's `LiveTableEdit.swift`) are named by no source outside their
            architecture package, so `tarwin-mm` revokes through none of them,
            and "IPIs otherwise" has run only in the probes above.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "20")
            .docAttribute("audit-node-source-lines", "21951-21964")

        DocMarkdown(#"""
        §18.4 had no entry for the three targets. "Exception entry saves the
            interrupted context, applies the CPU's speculative-execution
            mitigations for the transition (section 25.8), and dispatches": the
            entry assembly saves the frame and runs the mitigation before the
            first indirect branch or return of the entry
            (`tarwin-arch-aarch64/Sources/TarwinArchAarch64Asm/Entry.S:1387`, the
            per-CPU branch-history form; `tarwin-arch-x64/Sources/TarwinArchX64Asm/Entry.S:1377`,
            user to kernel only; `tarwin-arch-rv64/Sources/TarwinArchRv64Asm/Entry.S:94`,
            `:593`, AR-056), then calls a dispatch symbol. The classification is
            one pure function a port: `armExceptionDisposition`
            (`tarwin-arch-aarch64/Sources/TarwinArchAarch64/ExceptionDispatch.swift:86`),
            `x64ExceptionDisposition` (`tarwin-arch-x64/…/ExceptionDispatch.swift:103`),
            `rvExceptionDisposition` (`tarwin-arch-rv64/…/ExceptionDispatch.swift:68`),
            each returning system call, interrupt, machine check, `copyFixup`
            (the expected fault of a copy routine, §10.3), a user fault of a
            stated kind, or `kernelPanic`. The linked kernel defines the dispatch
            symbols
            (`tessera/build/tarwin-kernel/Sources/TarwinKernel/ArchAarch64.swift:221`,
            `ArchX64.swift:227`, `ArchRv64.swift:141`) and resumes a `copyFixup`.
            **Gaps:** (a) "User faults follow section 11.4": the user-fault kinds
            (`ArmUserExceptionKind`, `X64UserExceptionKind`, `RvUserExceptionKind`)
            are named by no source outside the three `ExceptionDispatch.swift`
            files, so nothing turns one into the exception delivery of §11.4;
            the kernel halts on it, which no user thread can yet reach. (b)
            "Kernel faults are … panics (section 30)": on `kernelPanic`, and on
            every other disposition but `copyFixup`, the three dispatch functions
            call `archHalt()`; `tarwin-panic` is not entered, so a kernel fault in
            the linked image stops the processor without a panic record, a stop
            of the other CPUs or a reboot (§30.1; the panic path's own evidence is
            the live probe of §30). (c) the interrupt and machine-check
            dispositions halt as well: no handler of §18.2 or §18.5 is behind
            them.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "21")
            .docAttribute("audit-node-source-lines", "21965-21996")

        DocMarkdown(#"""
        §18.5 ("Correctable memory errors are counted per page; a page whose
            count crosses a threshold is retired"): the counters and threshold are
            `MonitoredPageArena` (`tarwin-mm/Sources/TarwinMM/PageHealth.swift:12`).
            **Gap:** its one user is the read-queue pin pool
            (`tarwin-mm/Sources/TarwinMM/ReadQueuePins.swift:20`, `:71`, `:87`),
            which answers every uncorrectable error as kernel memory
            (`{ _ in .kernelOrUnknown }`, `:88`); the page allocator the memory
            stage starts is not a monitored arena, nothing calls `corrected(at:)`
            or `uncorrectable(at:)` on the pool outside tests, and the three
            architecture classifiers above produce actions no source reads. So no
            page of a running kernel is counted or retired.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "22")
            .docAttribute("audit-node-source-lines", "21997-22007")

        DocMarkdown(#"""
        §18.5 ("the crash handler records a crash report for it (section
            28.4) whose cause is `MemoryError` and which names the retired
            page", TW-027). **Gap: the crash report cannot say either.** The
            report's fixed header
            (`tarwin-trace/Sources/TarwinTrace/CrashReport.swift:120`) carries a
            32-bit LibTessera fault reason, the fault address, process and
            thread; no source outside the architecture packages defines a
            `MemoryError` cause (searched for `memoryError`: only the kernel
            panic cause `uncorrectableMemoryError`,
            `tarwin-panic/Sources/TarwinPanic/PanicCause.swift:14`), and the
            format has no field for a physical page. The kernel-memory half
            ("in kernel memory it panics") has its panic cause and diagnostic
            (`tarwin-trace/Sources/TarwinTrace/Diagnostics.swift:50`), reached
            by no machine-check handler (gap (c) of §18.4).
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "23")
            .docAttribute("audit-node-source-lines", "22008-22021")

        DocMarkdown(#"""
        Re-read clause by clause, caller by caller, at 5046 (searches as at
          2750: the sources, not the tests or the on-target probes, of
          `tessera-packages/tarwin` and `tessera-packages/tessera/build`). No
          test was run in this round. What changed since 2750, and what did
          not:
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "24")
            .docAttribute("audit-node-source-lines", "22023-22027")

        DocMarkdown(#"""
        §18.4 ("Kernel faults are either expected faults in copy routines
            (section 10.3) or panics (section 30)"). **Gap (b) of 2750 is
            closed in the linked kernel.** The three dispatch functions
            (`tessera/build/tarwin-kernel/Sources/TarwinKernel/ArchAarch64.swift:196`,
            `ArchX64.swift:229`, `ArchRv64.swift:144`) resume a `copyFixup` and
            hand every other disposition to `panicOnKernelFault`
            (`Panic.swift:326`), which enters `tarwinPanic` with the cause
            `kernelFault`, the program counter, the fault address and the
            syndrome, and the trap frame as its context; `archHalt()` is left
            for a frame or a copy-fault table the dispatch cannot read. The
            panic's own evidence is in section 30. **What stands:** the
            interrupt, system-call, machine-check and user-fault dispositions
            take that same path, so each is reported as a kernel fault: the
            composition enables no interrupt source and has no user thread
            (the comment at `ArchX64.swift:226`, `ArchRv64.swift:141`), and
            gaps (a) and (c) of 2750 are unchanged (the user-fault kinds are
            still named by no source outside the three `ExceptionDispatch.swift`
            files; section 11.4 has the delivery side). The panic asks no other
            processor to stop (`Panic.swift:255`, "No other processor is
            started by this composition"), so the stop IPI of §18.3 has no
            caller there either.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "25")
            .docAttribute("audit-node-source-lines", "22028-22048")

        DocMarkdown(#"""
        §18.2 rule 1, in the native device space (DV-099, the change
            recorded in section 19.2; not in this entry before).
            `KernelDeviceSpace.deliver(route:acknowledgeAndMask:notify:)`
            (`tarwin-device/kernel/Sources/TarwinDeviceKernel/KernelDeviceSpace.swift:1188`)
            is "the kernel's handler": it acknowledges and masks, moves the
            interrupt's one atomic state from armed to delivered, raises
            `signaled` on the `Interrupt` object and hands the object to
            `notify`; it takes no lock and its work does not depend on the
            number of interrupts. `complete` (`:1149`) is `Interrupt.complete`:
            it clears the signal, arms the state and calls the hardware's
            `unmask`, and `KernelDeviceContext` reaches it from a handle name
            (`KernelDeviceInterrupts.swift:174`). **Gaps:** (1) `deliver` is
            called by the package's tests only
            (`kernel/Tests/TarwinDeviceKernelTests/Host.swift:244`,
            `InterruptTests.swift:222`); no interrupt entry of an architecture
            package or of a kernel composition calls it, since none takes a
            device interrupt (above). (2) The `notify` that "wakes its waiters
            and posts to the port a driver bound with `Object.waitAsync`" is
            supplied by the tests, which read the object's signals; no source
            joins it to the observers of `TarwinIPCKernel` (section 9), so no
            interrupt has posted a packet to a port through this path. (3)
            Rule 2 (5 µs) is unmeasured, as before.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "26")
            .docAttribute("audit-node-source-lines", "22049-22070")

        DocMarkdown(#"""
        §18.2 rule 1, two mechanisms. The older one is still on main:
            `PortInterrupt` and `BoundDriverInterrupt`
            (`tarwin-device/Sources/TarwinDevice/PortInterrupt.swift:7`,
            `InterruptCall.swift:9`) fix a port and a key in the kernel when
            the interrupt object is made and post a packet of their own kind
            (`PortInterrupt.swift:25`, `kind: 11`). It is what
            `device.interrupts` of the conformance guest
            (`conformance/guest/Sources/GuestCases/Devices.swift:948`, `:1245`)
            and the virtio qtest tool run, and it has no caller in the native
            kernel packages. No system call gives it its port: `DeviceSlot.interrupts`
            and `allocateVectors` return handles and take none. The native
            device space instead raises the object's signal (DV-099 item 1: "No
            separate bind call exists in the ABI, and §18.2 rule 1's port
            completion is the wait-async packet"). The specification said only
            "posts a completion to the port the driver bound it to". **Corrected
            at 5046 (TW-045):** rule 1 now says that the handler asserts
            `SIGNALED`, that the binding is `Object.waitAsync` on the `Interrupt`
            handle and the completion its `Signal` completion, and that
            `Interrupt.complete` clears the signal and unmasks. **Gap this
            leaves:** the one on-target evidence of rule 1 (`device.interrupts`,
            aarch64) exercises the mechanism the rule no longer describes; the
            mechanism it describes has host tests only.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "27")
            .docAttribute("audit-node-source-lines", "22071-22092")

        DocMarkdown(#"""
        §18.2 rule 3 ("allocated per `DeviceSlot`, routed to the CPUs on
            which the driver's threads run, and remapped by the IOMMU"). The
            `allocate` closure that 2449 found unimplemented now has a native
            implementation: `KernelDeviceContext.withLockedVectorAllocation`
            (`KernelDeviceInterrupts.swift:87`) calls
            `KernelDeviceSpace.allocateVectors` (`KernelDeviceSpace.swift:1019`),
            which makes the vector objects in the slot's fixed run and asks the
            composition's `DeviceInterruptHardware.allocateVectors`
            (`DeviceInterrupts.swift:41`) to "route them toward the driver
            process's CPUs, install their interrupt-remapping entries for the
            lease's group and epoch, and leave them masked"; a failed copy of
            the names gives the vectors back. So allocation per slot is
            implemented and the other two obligations are the hardware's.
            **Gap:** the conformers of `DeviceInterruptHardware` are
            `NoDeviceInterrupts` (`:58`), which allocates nothing, and the test
            board (`kernel/Tests/TarwinDeviceKernelTests/Board.swift:381`). No
            source implements it over a GIC ITS, an IOAPIC with a remapping
            table or an IMSIC, the protocol's `allocateVectors` takes no CPU and
            nothing tells its implementer where the driver's threads run, and no
            IOMMU backend remaps interrupts (next item). The hosted machine's
            `allocateMessageVectors`, `signalMessage` and `routeMessageVector`
            (`tarwin-arch-hosted/Sources/TarwinArchHostedMachine/MessageVectors.swift:50`,
            `:124`, `:138`) are still called by nothing outside
            `tarwin-arch-hosted`.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "28")
            .docAttribute("audit-node-source-lines", "22093-22116")

        DocMarkdown(#"""
        §18.1, x64 row, and rule 3's remapping: unchanged.
            `x64WriteInterruptRemappingEntry`
            (`tarwin-arch-x64/Sources/TarwinArchX64/InterruptControllers.swift:276`)
            has no caller; the same searches of `tarwin-device` (`IRTA`,
            `interruptRemap`, `IntTab`, MSI page tables) find nothing but the
            admission predicate
            (`tarwin-security/Sources/TarwinSecurity/IommuSecurity.swift:53`).
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "29")
            .docAttribute("audit-node-source-lines", "22117-22123")

        DocMarkdown(#"""
        §18.1, rv64 and aarch64 rows: unchanged. `RvWiredMSI`
            (`tarwin-arch-rv64/Sources/TarwinArchRv64/WiredMSI.swift:4`) is
            named by no other source; `ArmGICCPUInterface.initializeForTarwin`
            (`tarwin-arch-aarch64/Sources/TarwinArchAarch64/ArchitecturalPrimitives.swift:581`)
            is called by the on-target probes only, so no composition delivers
            the watchdog or a profiling interrupt as a pseudo-NMI (the policy is
            `GICPriority.swift:73`, `:144`; the `:63` cited above was the line
            at 2180).
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "30")
            .docAttribute("audit-node-source-lines", "22124-22131")

        DocMarkdown(#"""
        §18.3: unchanged. The live-edit sequences
            (`ArmLiveEditSequence`, `X64LiveEditSequence`, `RvLiveEditSequence`)
            are named by no source outside their architecture package; the
            identifier switches (`switchArmUserRoot` with `armAssignASID`,
            `switchX64UserRoot`, `switchRv64UserRoot`) and the kernel IPI
            senders (`armSendKernelIPI`, `x64SendKernelIPI`, `x64BroadcastStop`,
            `rvSendKernelIPI`) are called by nothing outside their package and
            the probes; kcore's `RemoteCall` queue and `ContextIDGenerations`
            are named, outside kcore, by the three ports' `AddressSpaceID.swift`
            and the hosted machine's `Machine.swift` only; and `HostedTranslationUnit` (now
            `tarwin-arch-hosted/Sources/TarwinArchHostedMachine/KernelTranslation.swift:349`,
            with `install` at `:501`, `invalidateLocal` at `:527`,
            `invalidateBroadcast` at `:556` and `staleTranslationCount` at
            `:700`) is still used by nothing outside `tarwin-arch-hosted`. So
            rescheduling, remote calls, stopping CPUs, shootdown and switches
            without a flush have run in the probes cited above and in no
            kernel, as section 12 records for the scheduler itself.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "31")
            .docAttribute("audit-node-source-lines", "22132-22148")

        DocMarkdown(#"""
        §18.5: unchanged. `MonitoredPageArena`
            (`tarwin-mm/Sources/TarwinMM/PageHealth.swift:12`) is held only by
            the read-queue pin pool (`ReadQueuePins.swift:22`, with
            `corrected(at:)` at `:86` and `uncorrectable(at:)` answered
            `.kernelOrUnknown` at `:102`); the three architecture classifiers
            (`armMemoryErrorAction`, `RAS.swift:290`; `x64MemoryErrorAction`,
            `CorrectedMemory.swift:143`; `rvMemoryErrorAction`,
            `MemoryError.swift:64`) and `terminateUserMappings` are read by no
            source outside the file that defines each; the crash report's
            header (`tarwin-trace/Sources/TarwinTrace/CrashReport.swift:120`)
            still has no `MemoryError` cause and no field for a retired page
            (TW-027); and the hosted machine's `takeException`,
            `injectMemoryError`, `resolveMemoryError` and `retirePage`
            (`Exceptions.swift:170`, `MemoryErrors.swift:362`, `:418`, `:433`)
            are called by nothing outside `tarwin-arch-hosted`. The
            machine-check disposition of the linked kernel is now a
            `kernelFault` panic, not the `uncorrectableMemoryError` panic
            (`tarwin-panic/Sources/TarwinPanic/PanicCause.swift:234`) that "in
            kernel memory it panics" has a cause for: nothing reads the error
            record to tell a memory error from another machine check.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "32")
            .docAttribute("audit-node-source-lines", "22149-22168")

        DocMarkdown(#"""
        Folded at 11796 (AA-068, the change of 11752; read,
          `MachineCheckTests` run here, 5 passed), §18.5. aarch64 now has the
          exception-delivered decoder the entry above says was missing:
          `ArmSErrorSyndrome` accepts only well-formed SError evidence and
          distinguishes implementation-defined, reserved, corrected and every
          architected uncorrected asynchronous error type
          (`tarwin-arch-aarch64/Sources/TarwinArchAarch64/MachineCheck.swift:49`
          to `:82`); `armMemoryErrorException` separately recognizes the
          synchronous external-abort and parity/ECC fault statuses, their
          table-walk levels, instruction fetches and whether the vector came
          from user execution, while refusing ordinary memory faults and other
          vectors (`:124` to `:186`). The tests cover every architected AET,
          malformed evidence and the synchronous forms. **Gaps that stand:**
          this is a pure decoder. Nothing outside `MachineCheck.swift` and its
          tests names `armMemoryErrorException` or `ArmSErrorSyndrome`; the
          linked kernel's machine-check disposition still takes the generic
          `kernelFault` panic path, and no source joins the decode to
          `armMemoryErrorAction`, ownership lookup, per-page counting,
          termination, retirement or the `uncorrectableMemoryError` panic. The
          §18.5 composition gaps above are unchanged.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "33")
            .docAttribute("audit-node-source-lines", "22169-22188")

        DocMarkdown(#"""
        §18.1 in the linked kernel at 5274 (IM-028, IM-029; read at 5284,
          not run). The entry of 5046 said the linked kernel has "no machine
          that supplies its interrupt hardware"; for the processor's own timer
          it now has one.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "34")
            .docAttribute("audit-node-source-lines", "22189-22192")

        DocMarkdown(#"""
        aarch64: the GICv3 distributor and redistributors are found in the
            device tree by the compatible string `arm,gic-v3`
            (`interruptControllerRegisters`,
            `tessera/build/tarwin-kernel/Sources/TarwinKernel/ArchAarch64.swift:205`),
            mapped with device attributes below the end of the allocator range
            (`mapDeviceRegisters`, `DeviceMemory.swift:73`), and brought up
            through `tarwin-arch-aarch64`'s `ArmGICDistributorMMIO`,
            `ArmGICRedistributorMMIO` and `ArmGICCPUInterface` with the
            pseudo-NMI priority policy (`archStartTimer`, `:263`); interrupt 26
            is acknowledged and finished in the dispatch (`:398`). x64: the
            local APIC in x2APIC mode with every local input but the timer
            masked (`ArchX64.swift:268`), vector 32. rv64: the supervisor timer
            interrupt enabled in `sie` (`ArchRv64.swift:155`); a hart's timer
            does not pass through the IMSIC, so no AIA code is involved.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "35")
            .docAttribute("audit-node-source-lines", "22193-22206")

        DocMarkdown(#"""
        **Gaps (§18.1):** the timer is the one interrupt each composition
            enables, and any other interrupt is a kernel fault
            (`ArchAarch64.swift:365`, "The one interrupt this composition
            enables"). So no ITS or LPI on aarch64, no IOAPIC and no interrupt
            remapping on x64, no IMSIC or APLIC on rv64 is programmed by a
            linked kernel, and the pseudo-NMI policy is installed with nothing
            that raises one (§30's watchdog gap). The remapping gap of 2750 and
            5046 stands.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "36")
            .docAttribute("audit-node-source-lines", "22207-22214")

        DocMarkdown(#"""
        **Gap (§5.2, "ACPI 6.4 or later on UEFI systems; device tree ...
            otherwise"):** the aarch64 composition finds its interrupt
            controller only in a device tree (`deviceTree`,
            `DeviceMemory.swift:48`, needs `info.deviceTree`); it reads no MADT.
            An aarch64 machine described by ACPI is refused at the scheduler
            stage. The staged boots hand it QEMU's own tree (IM-030). The tree
            walk also takes a controller only at depth one below the root, the
            place QEMU's `virt` puts it.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "37")
            .docAttribute("audit-node-source-lines", "22215-22222")

        DocMarkdown(#"""
        §18.2 to §18.5: unchanged. No `Interrupt` object exists in the
            linked kernel and no device interrupt is enabled, so the delivery
            of §18.2 rule 1 (TW-045) still runs on no target; §18.3: one
            processor, no IPI.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "38")
            .docAttribute("audit-node-source-lines", "22223-22226")

        DocMarkdown(#"""
        §18.4 ("Exception entry saves the interrupted context ... and
            dispatches"): the three dispatches now return from one interrupt
            kind and run thread work on the way out (`tarwin_aarch64_thread_work`,
            `ArchAarch64.swift:360`; `ArchRv64.swift:182`; `ArchX64.swift:313`
            calls `runThreadWork`), the first preemption point of a linked
            kernel (§12).
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "39")
            .docAttribute("audit-node-source-lines", "22227-22232")

        DocMarkdown(#"""
        Folded at 8116 (DV-113 and DV-114, the changes of 7945 and 8057;
          read, tests run). §18.1 ("Interrupt remapping is mandatory: devices
          cannot target arbitrary vectors") and §18.2 rule 3 ("remapped by the
          IOMMU") now have the AMD backend beside the Intel one of DV-112:
          `AmdViInterruptTable`
          (`tarwin-device/Sources/TarwinDevice/AmdViInterrupts.swift:67`;
          `attach` `:99`, `detach` `:123`) is the per-device interrupt table of
          an `AmdViUnit`, and `AmdViUnit.start` now writes every device entry's
          interrupt word as valid and blocking, so a device raises nothing
          until a table is attached (before 7945 the word was zero, which the
          unit forwards unchecked). A unit that does not report 128-bit entries
          with 32-bit destinations (`interruptRemapping`, `AmdVi.swift:149`,
          `:221`) gets no table and its devices stay blocked.
          `firmwareVtdInterruptSource` (`Dmar.swift:20`) and
          `firmwareAmdViInterruptSource` (`Ivrs.swift:29`) read from DMAR and
          IVRS the identifier under which an I/O APIC or a timer block raises
          its requests (`FirmwareInterruptSource`, `Ivrs.swift:18`); a source
          named twice or by none is refused, and the IVRS pass-through settings
          are not honoured. Tests `tests/TarwinDeviceTests/AmdViInterrupts.swift`,
          `Dmar.swift`, `Ivrs.swift`, run here (see the header).
          **Gaps that stand:** nothing outside `tarwin-device` names
          `AmdViInterruptTable`, `VtdInterruptRemapping`,
          `firmwareVtdInterruptSource` or `firmwareAmdViInterruptSource`: no
          linked kernel starts a unit, attaches a table or programs an I/O APIC
          entry through one, so on x64 the "mandatory" of §18.1 is a mechanism
          with host evidence only. No table is exercised against an emulated or
          real IOMMU.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "40")
            .docAttribute("audit-node-source-lines", "22234-22260")

        DocMarkdown(#"""
        Folded at 9418 (AA-064, the change of 9294; read), §18.1 ("aarch64
          | GICv3 or GICv4.1 with ITS") with §5.2 ("ACPI 6.4 or later on UEFI
          systems; device tree (specification 0.4 or later) otherwise").
          `ArmFirmwareInterrupts`
          (`tarwin-arch-aarch64/Sources/TarwinArchAarch64/FirmwareInterrupts.swift`)
          is one description read from either source,
          `armFirmwareInterrupts(madt:gtdt:)` or
          `armFirmwareInterrupts(deviceTree:)`: the distributor, up to 16
          redistributor regions and 16 translation services, the five generic
          timers' interrupts and the first non-secure watchdog. What it cannot
          read it refuses; it maps and writes nothing.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "41")
            .docAttribute("audit-node-source-lines", "22261-22271")

        DocMarkdown(#"""
        Not in the specification: where the kernel learns the
            controller's addresses and the timer interrupts (AA-064 chooses
            the MADT and GTDT or the tree), and the fixed capacities. Left out
            by the row: lookups by interrupt-parent phandle, GICv2m frames and
            memory-mapped timer blocks.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "42")
            .docAttribute("audit-node-source-lines", "22272-22276")

        DocMarkdown(#"""
        **Gap that stands, stated by the row itself.** No source outside
            the file and `FirmwareInterruptsTests` names the type or either
            function. The linked kernel still walks the tree itself for an
            `arm,gic-v3` node and takes INTID 26 for its timer
            (`tessera/build/tarwin-kernel/Sources/TarwinKernel/ArchAarch64.swift:235`,
            `:200`), so an aarch64 machine described by ACPI alone still takes
            no interrupt in it, which §5.2 requires of UEFI systems.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "43")
            .docAttribute("audit-node-source-lines", "22277-22283")

        DocMarkdown(#"""
        Folded at 9418 (AX-059, the change of 9323; read, the probe not
          run), §18.5 ("Correctable memory errors are counted per page; a
          page whose count crosses a threshold is retired. An uncorrectable
          error in a user page terminates the processes mapping it and
          retires the page; in kernel memory it panics"). x64 now has the
          live side that the entries above lacked
          (`tarwin-arch-x64/Sources/TarwinArchX64/MachineCheck.swift`):
          `x64EnableMachineChecks` (`:138`) enables the banks, the corrected
          error interrupts and CR4.MCE; `x64ReadMachineCheckBank` (`:229`) and
          `x64AcknowledgeMachineCheck` (`:262`) read and clear a record;
          `x64MachineCheckDisposition` (`:393`) classifies it;
          `X64MachineCheckEvent.outcome` (`:484`) says whether the interrupted
          program resumes, its thread ends, the kernel continues at a
          user-copy fixup (§10.3) or panics. The dispositions carry the
          section's three outcomes: a corrected memory error is counted and
          retired at the threshold, an uncorrected one in a page only user
          mappings hold gives `retirePage` with `terminateUserMappings`, and
          anything else in kernel memory is fatal.
          `tests/MachineCheckProbe/run.sh` injects four errors through QEMU's
          monitor and takes three of them on vector 18; `platform-tests.sh:35`
          runs it.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "44")
            .docAttribute("audit-node-source-lines", "22284-22304")

        DocMarkdown(#"""
        Not in the specification, chosen by AX-059: the registers, the
            shared-bank test, Intel's recovery classes, that AMD's signaled
            uncorrected errors are always fatal, and that a kernel-mode machine
            check is survived only at a user-copy fixup. The last is narrower
            than "in kernel memory it panics" only in that an error in a
            *user* page the kernel was copying fails the copy instead of
            ending the kernel, which §10.3 and §18.4 already allow. No text
            was changed.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "45")
            .docAttribute("audit-node-source-lines", "22305-22312")

        DocMarkdown(#"""
        **Gaps that stand.** No source outside the file, its tests and
            its probe calls any of the functions: the linked kernel's x64
            dispatch still answers `.machineCheck` with the halt of gap (c)
            above (`tessera/build/tarwin-kernel/Sources/TarwinKernel/ArchX64.swift:345`),
            enables no bank, and nothing reads the actions
            (`X64MemoryErrorAction`) into `MonitoredPageArena` or a process
            termination. So "no page of a running kernel is counted or
            retired" holds, and the crash-report gap (TW-027) is untouched.
            The change adds nothing for aarch64 or rv64. `MachineCheckTests`
            was run here (see the header); the QEMU probe was not.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "46")
            .docAttribute("audit-node-source-lines", "22313-22322")

        DocMarkdown(#"""
        Folded at 13150 (AA-074, the change of 13150; read, tests not run),
          §18.3's TLB maintenance and §23.1's guest address regimes on aarch64.
          `armStage2TlbiOperand`
          (`tarwin-arch-aarch64/Sources/TarwinArchAarch64/StageTwoInvalidation.swift:30`
          to `:50`) now takes the virtual machine's stage-two input address width
          explicitly, accepts the architectural 25-to-56-bit range, requires page
          alignment and rejects an IPA outside the width instead of hard-coding
          the prior 36-bit composition; the executing invalidation carries that
          width through (`:59` to `:69`). The compatibility spelling remains the
          36-bit form. **Gap:** searched at 13194, the operand builder is used by
          architecture and memory-conformance tests only; no hypervisor or kernel
          invalidation composition calls it. This is a more exact primitive, not a
          running §18.3/§23.1 path. Status unchanged.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "47")
            .docAttribute("audit-node-source-lines", "22324-22336")
    }
}
