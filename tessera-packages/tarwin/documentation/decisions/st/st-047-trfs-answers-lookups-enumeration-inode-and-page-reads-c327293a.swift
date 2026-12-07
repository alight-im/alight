import DocKit

/// DocKit conversion of `ST-047` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "ST-047 — TRFS answers lookups, enumeration, inode and page reads from an index: a copy-on-write…", path: "tarwin/decisions/st/st-047-trfs-answers-lookups-enumeration-inode-and-page-reads-c327293a")
enum DecisionST047TrfsAnswersLookupsEnumerationInodeAndC327293A {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        TRFS answers lookups, enumeration, inode and page reads from an index: a copy-on-write search tree of the live state, one 4096-byte node per sector, whose root is named by a 40-byte reference at bytes 4056…4095 of the last record of each transaction (the name area ends at 4055). The record chain is written exactly as before and stays the history; the index must give the answers a chain walk gives, and `SnapshotIndexTests` holds the two against each other under random operations. Supersedes the chain rescans of ST-042 for volumes that carry an index.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        TRFS.md allowed indexed lookups as a compatible optimization and Tarwin.md §34.2 gates file-system operations; a lookup that reads the whole history cannot meet a gate on a volume that has been in use. Keeping the chain unchanged keeps recovery (anchor, head, hash) the same small algorithm and gives a checker an independent description of the state.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1654, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
