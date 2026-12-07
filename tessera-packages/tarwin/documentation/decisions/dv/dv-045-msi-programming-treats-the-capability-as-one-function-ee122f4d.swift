import DocKit

/// DocKit conversion of `DV-045` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "DV-045 — MSI programming treats the capability as one function-wide exact allocation, never as…", path: "tarwin/decisions/dv/dv-045-msi-programming-treats-the-capability-as-one-function-ee122f4d")
enum DecisionDV045MsiProgrammingTreatsTheCapabilityAsEE122F4D {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        MSI programming treats the capability as one function-wide exact allocation, never as independent reusable vector slots. Delivery is disabled before the complete base address, 16-bit base data and multiple-message count are replaced; the whole message is verified while disabled, all allocation mask bits are set when per-vector masking exists, and only then is MSI enabled. The base message data must have the low log2(count) vector-selection bits zero. Activation verifies the exact message before clearing one mask bit; without per-vector masking activation is complete at MSI enable because hardware supplies no narrower gate. Retirement disables the whole function-wide allocation and then masks it when possible.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin §19.2 requires exact atomic MSI allocation but does not specify safe config mutation. MSI hardware has one shared address/data/count rather than per-vector entries, so independent allocation would falsely imply reuse that the architecture cannot provide. Programming while disabled is the only universal partial-message fence; the optional mask bits provide the narrower activation gate when present. Requiring zero vector-selection data bits makes the mapping from kernel vector ordinal to hardware-delivered data exact instead of implementation-defined.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1153, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
