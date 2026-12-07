import DocKit

/// DocKit conversion of `HV-017` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "HV-017 — SVM host mode is offered only when CPUID Fn8000_000A reports nested paging, next-RIP…", path: "tarwin/decisions/hv/hv-017-svm-host-mode-is-offered-only-when-cpuid-e2499504")
enum DecisionHV017SvmHostModeIsOfferedOnlyE2499504 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        SVM host mode is offered only when CPUID Fn8000_000A reports nested paging, next-RIP save, flush-by-ASID, decode assists and AVIC, and VM_CR.SVMDIS is clear. The VMCB control area intercepts physical interrupts, NMI, SMI, INIT, CPUID, HLT, all port I/O and MSR access through kernel-private permission maps, shutdown, every SVM instruction, XSETBV and #MC, plus the exceptions the VMM asked to see. ASIDs come from a per-CPU generation pool that flushes the whole guest TLB when it wraps. A nested page fault carries no instruction length, so MMIO decode takes its bytes from the VMCB decode assist and its length from the decode itself.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 5.1 names only "SVM with NPT and AVIC"; next-RIP, decode assists and flush-by-ASID are what keep exits exact and TLB reuse safe without the kernel re-reading guest memory, so a CPU lacking them is refused rather than emulated weakly (section 1.4.5)
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1567, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
