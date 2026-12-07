import DocKit

/// DocKit conversion of `PR-003` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PR-003 — Direct probe loads and stores are accepted only in array and per-CPU-array maps, with…", path: "tarwin/decisions/pr/pr-003-direct-probe-loads-and-stores-are-accepted-only-cab5d49a")
enum DecisionPR003DirectProbeLoadsAndStoresAreCAB5D49A {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Direct probe loads and stores are accepted only in array and per-CPU-array maps, with an exclusive element-index bound and byte range proved by the compiler. Hash tables and rings are reachable only through their fixed helpers.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Direct writes could corrupt open-addressing tombstones or ring cursors. Arrays have no invariant beyond bounds, so proven direct access preserves the fast path.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 334, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
