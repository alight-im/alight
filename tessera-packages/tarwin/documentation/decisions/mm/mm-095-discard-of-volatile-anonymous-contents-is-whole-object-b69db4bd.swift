import DocKit

/// DocKit conversion of `MM-095` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "MM-095 — Discard of volatile anonymous contents is whole-object: a pinned or sealed backed page…", path: "tarwin/decisions/mm/mm-095-discard-of-volatile-anonymous-contents-is-whole-object-b69db4bd")
enum DecisionMM095DiscardOfVolatileAnonymousContentsIsB69DB4BD {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Discard of volatile anonymous contents is whole-object: a pinned or sealed backed page defers the entire discard. The reclaim step tries other volatile objects if one cannot be discarded, before moving to compression or swap. File-cache lease reclamation retains its separate non-loss behavior.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        `Memory.lock` reports a single survival result and specifies zero contents after loss. Partial anonymous discard would leave surviving data under a false result, and a blocked first candidate must not hide another reclaimable object from the pressure policy.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 815, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
