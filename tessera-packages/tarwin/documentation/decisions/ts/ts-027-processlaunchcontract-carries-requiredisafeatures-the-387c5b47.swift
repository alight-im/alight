import DocKit

/// DocKit conversion of `TS-027` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "TS-027 — ProcessLaunchContract carries requiredIsaFeatures, the union of optional ISA feature…", path: "tarwin/decisions/ts/ts-027-processlaunchcontract-carries-requiredisafeatures-the-387c5b47")
enum DecisionTS027ProcesslaunchcontractCarriesRequiredisafeaturesThe387C5B47 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        ProcessLaunchContract carries requiredIsaFeatures, the union of optional ISA feature bits (TVISA section 30.4) across the process's images as computed by the loader, in the same bit currency as CpuOffer.features so placement confinement needs no translation. Zero means unconstrained placement, and the launch contract does not validate individual bits because their meaning is architecture-specific and the loader owns it.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin section 12.6 confines threads to CPUs having every feature the process's images use but does not say where the requirement is recorded. The launch contract is the only point where the loader's result meets the durable process record, and a single mask per process matches the spec's process-wide confinement rule.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 840, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
