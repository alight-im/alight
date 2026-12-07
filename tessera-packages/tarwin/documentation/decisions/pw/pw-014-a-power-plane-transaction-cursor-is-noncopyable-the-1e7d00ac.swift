import DocKit

/// DocKit conversion of `PW-014` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PW-014 — A power-plane transaction cursor is noncopyable.", path: "tarwin/decisions/pw/pw-014-a-power-plane-transaction-cursor-is-noncopyable-the-1e7d00ac")
enum DecisionPW014APowerPlaneTransactionCursorIs1E7D00AC {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A power-plane transaction cursor is noncopyable. The validated order itself is shareable immutable input, but ownership of how much of that order is currently suspended is unique to one sleep or shutdown controller.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin §26.3 requires exact reverse-order recovery but does not specify cursor ownership. A copied cursor could resume the same device twice or leave another copy believing it was still suspended; making the transaction noncopyable turns that split authority into a compile-time impossibility without changing the fixed-storage interface.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1108, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
