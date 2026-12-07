import DocKit

/// DocKit conversion of `ST-001` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "ST-001 — Positional TRFS range writes commit one authenticated copy-on-write page at a time.", path: "tarwin/decisions/st/st-001-positional-trfs-range-writes-commit-one-authenticated-copy-840b66b2")
enum DecisionST001PositionalTrfsRangeWritesCommitOne840B66B2 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Positional TRFS range writes commit one authenticated copy-on-write page at a time. Unaligned edge pages are merged through a caller-owned 4 KiB page after an authenticated read; full interior pages publish directly. A failure stops the range without a multi-page rollback.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        TRFS requires whole-page or EOF-fragment publication, while LibTessera File.write is positional and permits short transfers but does not make an entire scatter/gather range one transaction. Per-page copy-on-write is the narrowest composition of those rules; fabricating a multi-page atomicity primitive would require a format change the v1 spec does not define.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1359, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
