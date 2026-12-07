import DocKit

/// DocKit conversion of `MM-165` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "MM-165 — Address-space teardown drains the mapping AVL in two active-node passes: the first…", path: "tarwin/decisions/mm/mm-165-address-space-teardown-drains-the-mapping-avl-in-04a79734")
enum DecisionMM165AddressSpaceTeardownDrainsTheMapping04A79734 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Address-space teardown drains the mapping AVL in two active-node passes: the first unlinks every object-owner chain while all payloads are intact, and the second captures child links before visiting and returning each node to the existing free list. It does not rebuild the free list or reset distributed hash buckets by scanning empty provisioned slots. `lastDrainMappingVisits` counts exactly the active nodes released.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Process exit must release every mapping, but §13 does not make unused mapping-table capacity part of that work. A teardown scan would make process termination costlier merely because a larger machine provisioned more fixed records. Two tree traversals are still linear in mappings being destroyed and are required because owner-chain links are independent of tree order; capturing children before slot reset preserves the right subtree without allocation or a scan.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1254, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
