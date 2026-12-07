import DocKit

/// DocKit conversion of `OB-116` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "OB-116 — A counter-track descriptor is retired by output acceptance, never by interning or packet construction.", path: "tarwin/decisions/ob/ob-116-a-counter-track-descriptor-is-retired-by-output-93c4f6b5")
enum DecisionOB116ACounterTrackDescriptorIsRetired93C4F6B5 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A counter-track descriptor is retired by output acceptance, never by interning or packet construction. `PerfettoTrackAllocator` keeps the descriptor with the interned counter until `acceptCounterDeclaration` records that the sink accepted it; a refused descriptor is offered again on retry, an accepted one is not repeated even when the event after it is backpressured, and an allocator state transition that does not match that order makes the export step fail closed as invalid.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        OB-092 and OB-115 require the descriptor exactly once before the first counter event that uses its track, but the first composition retired it when the counter was interned. A sink that accepted the thread declaration and refused the counter declaration therefore let the retry emit the counter event with no descriptor in the stream: the shared tail was still correct, yet the exported evidence was not self-contained. Output acceptance is the only state boundary that satisfies both halves of the contract at once — retry after refusal, no duplicate after acceptance — because the sink is defined as accepting a complete packet or none.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 195, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
