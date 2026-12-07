import DocKit

/// DocKit conversion of `ST-024` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "ST-024 — A block zone action is part of BlockCommand and therefore part of the scheduler's fixed per-operation state.", path: "tarwin/decisions/st/st-024-a-block-zone-action-is-part-of-blockcommand-61386cc0")
enum DecisionST024ABlockZoneActionIsPart61386CC0 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A block zone action is part of `BlockCommand` and therefore part of the scheduler's fixed per-operation state. `BlockLimits.supportsShape` accepts an action exactly for `.zone` and rejects one for every other opcode. During publication the payload resolver supplies only DMA vector-list pinning; the scheduler reinstalls the command's action in the wire payload on first issue and every restart replay.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §20.1 requires zone operations and A.4's block record carries a zone action, but does not say which layer owns it. Treating it as payload resolution would let a replay after driver restart reinterpret the same request as a different zone operation. Keeping it with the ordered command preserves exactly-once request identity across epochs while still revalidating feature shape and DMA grants on every publication.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1382, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
