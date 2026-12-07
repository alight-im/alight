import DocKit

/// DocKit conversion of `BO-112` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "BO-112 — EarlyBootComposition binds x64 processor publication to the ACPI inventory admitted…", path: "tarwin/decisions/bo/bo-112-earlybootcomposition-binds-x64-processor-publication-to-deb8a650")
enum DecisionBO112EarlybootcompositionBindsX64ProcessorPublicationToDEB8A650 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `EarlyBootComposition` binds x64 processor publication to the ACPI inventory admitted through the immutable handoff RSDP root. `admitACPIProcessorInventory` validates the complete root chain into caller-pinned inventory scratch exactly once; discovery is not an IM-044 machine-state phase, but publication on x64 is exact refusal evidence without it. Before any publication write the startup controller must have the admitted population count and the same hardware and ACPI identities at every immutable inventory index. A handoff without an ACPI root is `processorInventoryAbsentInHandoff`, a missing artifact is `processorInventoryNotAdmitted`, root-chain or MADT malformation remains unchanged `ACPIProcessorDiscoveryFailure` evidence, and count or identity substitution is exact mismatch evidence rather than a second inventory opinion.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Sections 5.1 and 6.7 require firmware processor evidence and all-or-nothing publication but do not say which inventory artifact is authoritative. Binding publication to the immutable handoff root prevents a caller-supplied table or a second parse from becoming another opinion, while one-shot admission and comparison before the first publication write make absent, malformed and substituted inventory evidence exact. Tests: `EarlyBootCompositionTests` ACPI inventory cases.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 224, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
