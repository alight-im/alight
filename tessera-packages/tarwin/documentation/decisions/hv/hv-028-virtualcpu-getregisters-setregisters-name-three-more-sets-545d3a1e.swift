import DocKit

/// DocKit conversion of `HV-028` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "HV-028 — VirtualCpu.getRegisters/setRegisters name three more sets on x64, which with sets 0, 1…", path: "tarwin/decisions/hv/hv-028-virtualcpu-getregisters-setregisters-name-three-more-sets-545d3a1e")
enum DecisionHV028VirtualcpuGetregistersSetregistersNameThreeMore545D3A1E {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `VirtualCpu.getRegisters`/`setRegisters` name three more sets on x64, which with sets 0, 1 and 3 are the complete context of a stopped vCPU. Set 4 (24 words): SYSENTER_CS/ESP/EIP, STAR, LSTAR, CSTAR, SFMASK, KERNEL_GS_BASE, PAT, TSC_AUX, XCR0, CR2, DR0–DR3, DR6, DR7, the guest's time-stamp counter, an activity word (bit 0 halted, 1 waiting for startup, 2 blocked by STI, 3 blocked by MOV SS, 4 NMI blocked), the pending event (the VMX interruption-information word; high half the error code, or the instruction length of a software event), the paravirtual clock and steal-time enable registers, and the counter value at which the paravirtual clock reads zero. Set 5 (36 words): the in-kernel local APIC — IA32_APIC_BASE, TPR, LDR, DFR, SVR, the visible and pending error status, ICR, the seven LVT entries, the timer's divide, initial and current counts and TSC deadline, the NMI latch, and IRR, ISR and TMR; four reserved words are zero. Set 6 (512 words): the standard-format XSAVE image of the components the guest's CPUID offers. All three are refused as busy (22) while the vCPU runs and while its last exit is still owed a completion; a VMM settles a vCPU with `requestExit` and a `run` that returns canceled. A set that the processor or the APIC could not have produced is refused as invalid and nothing is installed. Other architectures refuse the sets as unsupported (10). The call layer hands these sets to its context (`RegisterCallContext.transferContextState`), which owns per-vCPU storage for them; `VMXGuestCpu.captureExtended`/`loadExtended` move set 4 (DR0–DR3, DR6 and the XSAVE area belong to the vCPU's thread context). A vCPU restored halted reports its wait exit again at its first `run` unless an interrupt is deliverable. The VMX machine monitor does not carry sets 4–6.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §23.3 gives the register calls but not the sets, and §24.4 requires snapshots of complete machine state and live migration: without the system-call MSRs, the debug and vector state, the in-kernel APIC with its timer and the pending event, a restored guest is not the one that was stopped. One set per owner (processor state the run path holds, the APIC, the thread's vector area) keeps each transfer a copy under the vCPU lock and each validation local. Requiring a settled vCPU keeps half-emulated instructions out of the format: the alternative is to serialise the kernel's pending completion, which would make its private state an interface. Carrying the clock origin lets the paravirtual clock continue rather than jump on restore. The 4 KiB vector image does not fit the call layer's stack scratch within the §8.3 kernel stack and the allocation-free profile (HV-027), hence the context hook.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1578, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
