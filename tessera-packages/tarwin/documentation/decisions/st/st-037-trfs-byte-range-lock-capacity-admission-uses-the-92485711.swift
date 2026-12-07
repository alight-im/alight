import DocKit

/// DocKit conversion of `ST-037` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "ST-037 — TRFS byte-range lock capacity admission uses the exact final canonical segment…", path: "tarwin/decisions/st/st-037-trfs-byte-range-lock-capacity-admission-uses-the-92485711")
enum DecisionST037TrfsByteRangeLockCapacityAdmission92485711 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        TRFS byte-range lock capacity admission uses the exact final canonical segment representation: one inserted lock first expands across the connected run of touching or overlapping same-owner/same-mode coverage, covered segments vanish, and only outside pieces of partially overlapped different-mode segments count. Overlay performs the same expansion before splitting so fixed storage never needs transient split slots that the final representation does not.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        ST-006 requires atomic fixed-slab behavior but does not define how capacity interacts with canonical coalescing. Counting uncoalesced pieces rejects valid locks even though the final state fits; splitting before coalescing can also exceed the slab transiently and lose an outer range if insertion fails. Computing the final connected same-mode interval once makes admission and mutation the same invariant rather than a conservative approximation.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1544, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
