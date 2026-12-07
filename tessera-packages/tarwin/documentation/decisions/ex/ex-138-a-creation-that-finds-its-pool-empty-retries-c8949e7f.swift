import DocKit

/// DocKit conversion of `EX-138` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "EX-138 — A creation that finds its pool empty retries while destroyed objects are still waiting…", path: "tarwin/decisions/ex/ex-138-a-creation-that-finds-its-pool-empty-retries-c8949e7f")
enum DecisionEX138ACreationThatFindsItsPoolC8949E7F {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A creation that finds its pool empty retries while destroyed objects are still waiting for readers to leave, for at most four reclaim passes.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        A grace period starts on one reclaim pass and ends on a later one, so the single pass made before reported `OutOfMemory` for a pool whose every slot was already destroyed. The bound keeps a stuck reader from holding a creator.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 928, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
