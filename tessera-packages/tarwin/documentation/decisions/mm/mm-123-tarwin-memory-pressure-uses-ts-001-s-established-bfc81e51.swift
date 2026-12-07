import DocKit

/// DocKit conversion of `MM-123` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "MM-123 — Tarwin memory pressure uses TS-001's established job-band encoding directly: band 0 is…", path: "tarwin/decisions/mm/mm-123-tarwin-memory-pressure-uses-ts-001-s-established-bfc81e51")
enum DecisionMM123TarwinMemoryPressureUsesTs001BFC81E51 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Tarwin memory pressure uses TS-001's established job-band encoding directly: band 0 is cached and least protected, band 5 foreground, and band 6 system-critical. Victim selection and pressure notices choose lower bands first; band 6 is never signalled, footprint-jetsammed or pressure-jetsammed.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §13.10 orders bands semantically but assigns no numbers. TS-001 already encodes lower numeric bands as reclaimed earlier and the task contract enforces that direction. Treating high numbers as less protected inverts job policy across package boundaries and can terminate foreground work before cached work.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 861, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
