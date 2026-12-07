import DocKit

/// DocKit conversion of `MM-149` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "MM-149 — Jetsam event serials are append-only and contiguous from one, so event lookup indexes…", path: "tarwin/decisions/mm/mm-149-jetsam-event-serials-are-append-only-and-contiguous-aa2aa3f8")
enum DecisionMM149JetsamEventSerialsAreAppendOnlyAA2AA3F8 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Jetsam event serials are append-only and contiguous from one, so event lookup indexes the fixed ledger directly by serial and verifies the stored serial as an invariant check. Events are never compacted or rewritten; capacity exhaustion remains an explicit recording failure.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §13.10 requires a jetsam event for every termination, while Tarwin's performance rule forbids diagnostic lookup cost proportional to accumulated termination history. §8.2 forbids implicit allocation, so the direct index uses the existing caller-owned event slots rather than a side table. Contiguity is already guaranteed by monotonic serial assignment, making this an exact representation rather than a lossy cache.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1238, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
