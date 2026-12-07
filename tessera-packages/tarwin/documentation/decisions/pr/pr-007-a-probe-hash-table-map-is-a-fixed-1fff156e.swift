import DocKit

/// DocKit conversion of `PR-007` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PR-007 — A probe hash-table map is a fixed 64-bit-key/64-bit-value object whose canonical slot…", path: "tarwin/decisions/pr/pr-007-a-probe-hash-table-map-is-a-fixed-1fff156e")
enum DecisionPR007AProbeHashTableMapIs1FFF156E {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A probe hash-table map is a fixed 64-bit-key/64-bit-value object whose canonical slot is 24 little-endian bytes: state byte, seven zero bytes, key and value. Its manifest `elementSize` is that complete internal slot size; probe code never chooses the layout or accesses slots directly, and the map owner supplies serialization plus the keyed hash.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin section 27 requires fixed-capacity hash tables but does not define their entry representation. Because direct access is forbidden, the internal slot can include open-addressing state without becoming probe-visible surface. Accounting the complete slot in `elementSize` makes attachment memory comparison exact rather than hiding metadata overhead.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 338, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
