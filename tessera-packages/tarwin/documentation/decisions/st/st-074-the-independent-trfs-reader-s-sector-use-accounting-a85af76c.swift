import DocKit

/// DocKit conversion of `ST-074` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "ST-074 — The independent TRFS reader's sector-use accounting is role based: cloned immutable…", path: "tarwin/decisions/st/st-074-the-independent-trfs-reader-s-sector-use-accounting-a85af76c")
enum DecisionST074TheIndependentTrfsReaderSSectorA85AF76C {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The independent TRFS reader's sector-use accounting is role based: cloned immutable file pages and index nodes shared by retained roots may be referenced again in the same role, while one sector authenticated in two different roles (metadata record, index node, link target or file page) is damage.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        TRFS copy-on-write and clone semantics require same-sector data sharing, so a blanket duplicate-reference refusal would reject valid images; cross-role reuse is the part that can only come from overwriting or type-confusing committed sectors.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2559, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
