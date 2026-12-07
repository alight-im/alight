import DocKit

/// DocKit conversion of `HV-001` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "HV-001 — Reserve/pin before installing mappings.", path: "tarwin/decisions/hv/hv-001-reserve-pin-before-installing-mappings-do-not-recycle-acd1fdd5")
enum DecisionHV001ReservePinBeforeInstallingMappingsDoACD1FDD5 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Reserve/pin before installing mappings. Do not recycle guest memory, a slot, or its translation domain until all invalidations complete.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Stale translations must never reach new owners. Partial device assignment stays quarantined.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 313, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
