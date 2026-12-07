import DocKit

/// DocKit conversion of `HV-018` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "HV-018 — x64 TSC scaling is one value type covering both hardware encodings: SVM's 8.32…", path: "tarwin/decisions/hv/hv-018-x64-tsc-scaling-is-one-value-type-covering-385a6e14")
enum DecisionHV018X64TscScalingIsOneValue385A6E14 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        x64 TSC scaling is one value type covering both hardware encodings: SVM's 8.32 TSC_RATIO and VMX's 16.48 multiplier, with a wrapping 64-bit offset. Guest TSC is `((host × ratio) >> fractionBits) + offset`; TSC-deadline arming converts a guest deadline to the first host count at or after it, never earlier. A ratio outside the hardware field is refused.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 23.4 requires TSC offset and scaling but not the arithmetic; using the hardware's own fixed-point form makes the kernel's deadline computation agree bit for bit with what the guest reads
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1568, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
