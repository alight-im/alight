import DocKit

/// Landed Tarwin evidence supplement for 18789–18819.
///
/// Converted from `tessera-packages/tarwin/docs/coverage.md` lines 938-1051.
/// The markdown original remains the canonical ledger until the DocKit pipeline
/// renders this tree end-to-end; do not delete it yet.
@DocPage(title: "Tarwin coverage sequences 18789–18819", path: "tarwin/coverage/sequences-18789-18819")
enum CoverageSequence18789To18819 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Landed evidence supplement: sequences 18789–18819").docHeading(1).tocID("landed-evidence-supplement-sequences-18789-18819")

        DocText(#"""
        The table above remains the milestone summary; this supplement records the Tarwin implementation and harness evidence landed after the previous supplement without changing the release-blocked status. Documentation-only folds, public-mirror work, Cairn infrastructure work and non-Tarwin framework work in the same sequence range are not listed as implementation evidence.
        """#)

        DocText(#"""
        Boot and measured-boot evidence: the admitted measured-boot pinning is now bound against every boot write transition (BO-146, copied centrally). The composition records both pinned extents — the event log and the boot-set bytes — at the one successful verification, and all four write-validation sites (publication, inventory parse, inventory establishment and startup-state scratch) refuse overlap as exact pre-write `OverlapsEventLog`/`OverlapsBootSet` evidence, so a later boot-chain write can no longer destroy the measurement authority the machine was verified over. tarboot kernel handoffs now require entropy and measured-log evidence: the post-exit Appendix A.1 handoff for an installed measured kernel is published only as a proof-carrying preparation (`PreparedMeasuredKernelHandoff` in tarboot) whose writer serialized and validated the exact TBIB and memory map it returns, with secondary-processor hold evidence required for publication and the architecture entry path still owing cache maintenance, final register state and the control transfer. These are boot-composition facts, not linked-kernel boot evidence.
        """#).docListItem()

        DocText(#"""
        Boot-chain IPC evidence: kernel-started services' startup writes are now object-identified (`BootStartupObjects` in tarwin-ipc/services). The boot object's capability directory is the explicit boundary between the two representations the boot chain speaks: `BootWiring` and `BootServiceTable` name kernel object identifiers because registration, discovery and death attribution are about object identity, while a channel write moves salted handle names out of a source handle table. The composition registers the object pointer and narrowed rights for each KOID its wiring may pass, the transport mints a fresh staging-table capability per entry while reserving the write, and the channel consumes those staging names exactly once, so an endpoint's exactly-once consumption releases the kernel's reference without a hidden directory reference keeping the end alive. Lookup and registration each walk one hash chain whose cost does not grow with unrelated registrations. These are package-composition facts, not native-boot evidence.
        """#).docListItem()

        DocText(#"""
        Machine-boundary and architecture evidence: the x64 ACPI system-reset probe is wired into the root gate and integrated into `platform-tests.sh`, completing the terminal-power matrix beside the aarch64 PSCI and rv64 SBI probes: checksum-valid RSDP, root-table and FADT discovery, wrong-space refusal, scalar-image inspection and the validated terminal system-I/O port write all execute on QEMU's q35 machine, with the pass marker immediately before the write plus QEMU's clean `-no-reboot` exit as the positive machine evidence and absent firmware reset-register evidence as the probe's own bounded NOT RUN boundary. The x64 probe harnesses' toolchain invocations now go through the compile queue, a harness discipline change rather than new machine evidence. These are QEMU machine-boundary facts, not physical-processor acceptance.
        """#).docListItem()

        DocText(#"""
        Diagnostics and recovery evidence: panic and kernel-dump evidence is now streamed and validated exactly before collection, export and rendering (PN-068 through PN-074, copied centrally). `readPanicEvidence` is the panic record's one no-allocation streaming reader: it validates the committed record and every complete log and trace tail before invoking a consumer, emits exactly one typed CPU value per CPU in CPU order, proves each trace item's CPU position from its tail's end and decodes the terminal log-tail record's canonical `PanicCause`, requiring its panic code to map to the same §35 diagnostic as the record's fixed cause section. Exact validation lives in tarwin-trace beside the formats; the recovery boot-diagnostic source accepts a previous kernel's panic record or kernel dump only when that proof validates it whole — corrupt, torn or unreadable dumps are absent evidence — while exporting exactly the committed bytes, and `tarwin-panic-inspect` renders one canonical line-oriented report in reader order with no partial diagnosis on invalid evidence. The hosted panic composition uses the hosted platform's real persistent error store rather than a second test firmware model. These are host-side and hosted-composition facts, not target-captured §35 diagnostic evidence beyond what the table records.
        """#).docListItem()

        DocText(#"""
        Memory evidence: the kernel memory space exposes serialized fault lookups (`faultLookup` in tarwin-mm/memory-kernel): one snapshot joins mapping, protection, backing and epoch evidence describing the same instant, which is the input the virtual-memory coordinator plans from, with package tests over demand-zero and backed mappings. This is a package-composition fact, not native memory-management acceptance.
        """#).docListItem()

        DocText(#"""
        Execution and hosted-composition evidence: the hosted kernel CPU entry state is isolated into its own composition (`KernelEntry` in tarwin-sched/hosted): per sections 6.7 and 8.4 a CPU has entropy, pointer keys and the execution controls of section 5 before it runs kernel code, its per-CPU base names one fixed cache-line-aligned block whose first variable is the logical processor number, and the entry record is evidence boot can compare with the machine's own state rather than a substitute for the CPU's rendezvous write. This is macOS user-mode development evidence, not native scheduler acceptance.
        """#).docListItem()

        DocText(#"""
        Time evidence: Tarwin-as-guest paravirtual timekeeping lands in tarwin-time (TS-193 through TS-196, copied centrally). Guest-side hypervisor detection (`ParavirtualHypervisor` with the guest ABI numbers in `ParavirtualGuestABI`) is bounded, allocation-free and probed once at boot: x64 requires CPUID leaf 1's hypervisor bit, recognizes Tarwin's signature at the architecture base and scans the bounded KVM-compatible interface range for a signature whose maximum leaf covers the feature leaf; aarch64 requires SMCCC 1.1 and proves PV_TIME through architecture discovery plus the PV_TIME query, with kick/yield only when the Tarwin vendor UID matches; rv64 interprets exactly the probed SBI STA and Tarwin extensions once VS-mode already proves virtualization, with absence of evidence selecting architectural or spin fallbacks rather than probing records or calls anyway. Section 23.7's guest-side paravirtual clock is read as a consistent copy of the x64 pvclock record — an even nonzero version surviving both payload barriers, a nonzero multiplier and an in-range shift, anything else being no-evidence to retry rather than a manufactured sample — with the pure conversion using the format's exact modular fixed-point arithmetic including wrapping deltas at the anchor; steal-time records of all three architectures (the x64 64-byte record, Arm DEN0057A paravirtualized time and the SBI steal-time accounting record) are read with each format's exact sequence discipline, and `StealTimeAccrual` charges only the publication delta bounded by each interval with the unconsumed remainder of a coarse publication carried into later intervals exactly, so stolen time is charged to no thread and `ran` plus `stolen` always sums to the elapsed interval. These are package-level facts with host tests, not guest-boot evidence on a hypervisor machine.
        """#).docListItem()
    }
}
