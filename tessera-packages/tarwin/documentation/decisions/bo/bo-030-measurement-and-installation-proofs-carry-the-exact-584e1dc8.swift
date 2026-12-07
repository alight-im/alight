import DocKit

/// DocKit conversion of `BO-030` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "BO-030 — Measurement and installation proofs carry the exact measured archive byte count and…", path: "tarwin/decisions/bo/bo-030-measurement-and-installation-proofs-carry-the-exact-584e1dc8")
enum DecisionBO030MeasurementAndInstallationProofsCarryThe584E1DC8 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Measurement and installation proofs carry the exact measured archive byte count and exact installed kernel reservation length. The post-exit UEFI handoff is published only from those proofs: TBIB kernel bases, slot and command options come from the installed measured kernel, the boot-set size comes from measurement, the kernel allocation must exactly match the measured reservation, and the writer validates the complete memory-map composition before changing output and writes the TBIB magic byte last.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin §§6.2, 6.4, 7.6 and Appendix A.1 require exact measured boot-set bytes, randomized private kernel placement and an accurate handoff map, but do not define how independent UEFI allocations compose without size or extent substitution. Binding those values in types closes the substitution and partial-publication gaps while leaving firmware allocation, cache maintenance and control transfer to the platform boot path.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 303, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
