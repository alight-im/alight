import DocKit

/// DocKit conversion of `FZ-046` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "FZ-046 — The trfs-journal target treats TRFS publication as four hostile-input surfaces rather…", path: "tarwin/decisions/fz/fz-046-the-trfs-journal-target-treats-trfs-publication-as-f35cca55")
enum DecisionFZ046TheTrfsJournalTargetTreatsTrfsF35CCA55 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The `trfs-journal` target treats TRFS publication as four hostile-input surfaces rather than one byte parser: raw anchor sectors are normalized into valid, blank, torn and checksum-valid malformed forms; two-anchor recovery includes read failure and head-verification refusal; committed-sector admission is a normalized operation lattice; and publication scripts run against a volatile-cache medium with power cut at a chosen write, flush or durable-anchor ordinal, including durable writes whose answer is lost after the bytes reach stable storage. The oracles are independent implementations of the anchor format, recovery selection, high-water state machine and publication ordering. A reboot creates a fresh writer incarnation, so fencing is per uncertain writer and never a permanent volume bricking; stable storage is the only state carried across the cut.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin sections 20.3 and 34.1 require crash-consistency negative coverage, but the journal has no single user byte stream beyond the anchor sector: most hostile inputs are operation order, media failure and power-cut position. Normalizing those inputs reaches the boundary cases random bytes almost never construct, especially checksum-valid malformed anchors and uncertainty after a durable write. Comparing stable generations after reboot is the exact crash-consistency property: either the old generation or the whole new generation may appear, never a partial high-water mark. Tests `JournalFuzzTests`; target `tarwin-fuzz --target trfs-journal`.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 3068, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
