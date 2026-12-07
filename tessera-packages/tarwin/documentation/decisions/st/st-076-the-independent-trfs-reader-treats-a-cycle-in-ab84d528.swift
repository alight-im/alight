import DocKit

/// DocKit conversion of `ST-076` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "ST-076 — The independent TRFS reader treats a cycle in the live directory parent edges as damage.", path: "tarwin/decisions/st/st-076-the-independent-trfs-reader-treats-a-cycle-in-ab84d528")
enum DecisionST076TheIndependentTrfsReaderTreatsAAB84D528 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The independent TRFS reader treats a cycle in the live directory parent edges as damage. Each directory may still be unlinked-but-open and therefore have no parent edge, but every edge that exists is followed; because a directory has at most one live parent entry, a valid chain forms a forest and a repeated directory cannot be reached.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        TRFS.md makes the namespace move operation reject directory cycles and gives every directory at most one parent through its single live name. A cyclic image is unreachable from the root and could only have been written by skipping that check, while merely lacking a parent edge is the specified state of an unlinked open directory.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2561, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
