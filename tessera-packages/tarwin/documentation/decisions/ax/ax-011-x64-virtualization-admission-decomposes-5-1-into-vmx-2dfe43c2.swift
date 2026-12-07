import DocKit

/// DocKit conversion of `AX-011` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AX-011 — x64 virtualization admission decomposes §5.1 into VMX or SVM evidence.", path: "tarwin/decisions/ax/ax-011-x64-virtualization-admission-decomposes-5-1-into-vmx-2dfe43c2")
enum DecisionAX011X64VirtualizationAdmissionDecomposes512DFE43C2 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        x64 virtualization admission decomposes §5.1 into VMX or SVM evidence. VMX requires the posted-interrupt pin control, secondary-control activation, EPT, unrestricted guest, four-level EPT walk and write-back EPT memory type to be allowed-one in the VMX capability MSRs; SVM requires nested paging and AVIC in CPUID leaf 0x8000000A.EDX. `X64TargetFeatures.mandatoryComplete` combines that evidence with the full CPU baseline, SMEP/SMAP/UMIP, x2APIC, invariant TSC and TSC-deadline facts rather than treating the VMX or SVM CPUID bit alone as virtualization support.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        CPUID VMX/SVM presence names the instruction family, not the architectural capabilities Tarwin requires. VMX capabilities are modelled by control MSRs whose high half states whether a control may be set to one, while SVM capabilities are CPUID leaf evidence; mixing those discovery formats into the fixed CPU snapshot would make boot parsers machine-dependent. Decomposing them preserves exact fail-closed admission without pretending that a raw VMX bit proves EPT or posted interrupts.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1333, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
