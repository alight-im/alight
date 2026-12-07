import DocKit

/// DocKit conversion of `MM-022` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "MM-022 — §13.13 footprint accounting uses opaque CompressedPage equality as the deduplication…", path: "tarwin/decisions/mm/mm-022-13-13-footprint-accounting-uses-opaque-compressedpage-7aeec5d5")
enum DecisionMM0221313FootprintAccountingUsesOpaque7AEEC5D5 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        §13.13 footprint accounting uses opaque `CompressedPage` equality as the deduplication key: a process integrator sums each distinct compressed block's stored bytes once, while resident memory counts only exclusively owned frames.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Clone-shared compressed blocks and copy-on-write frames are not private memory, so per-object byte totals would either double count or undercount. Opaque equality gives the integrator exactly the identity it needs without exposing compressed-pool internals.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 613, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
