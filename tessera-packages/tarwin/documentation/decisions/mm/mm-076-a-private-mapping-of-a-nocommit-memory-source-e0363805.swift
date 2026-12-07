import DocKit

/// DocKit conversion of `MM-076` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "MM-076 — A Private mapping of a NoCommit Memory source carries the NoCommit precommit…", path: "tarwin/decisions/mm/mm-076-a-private-mapping-of-a-nocommit-memory-source-e0363805")
enum DecisionMM076APrivateMappingOfANocommitE0363805 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A Private mapping of a NoCommit Memory source carries the NoCommit precommit restriction in its mapping-owned clone, including after the source handle and binding retire; decommit remains allowed.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        LibTessera §6.2 forbids precommit on NoCommit memory. Copy-on-write mapping changes write ownership but does not turn a reserve-only source into an eagerly committable view, and the clone can outlive the source binding.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 796, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
