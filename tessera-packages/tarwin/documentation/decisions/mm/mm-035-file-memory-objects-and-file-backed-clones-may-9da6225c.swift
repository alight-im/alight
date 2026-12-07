import DocKit

/// DocKit conversion of `MM-035` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "MM-035 — File memory objects and file-backed clones may be volatile.", path: "tarwin/decisions/mm/mm-035-file-memory-objects-and-file-backed-clones-may-9da6225c")
enum DecisionMM035FileMemoryObjectsAndFileBacked9DA6225C {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        File memory objects and file-backed clones may be volatile. A pager lease is volatile reclaimable memory, but releasing it is not content loss because the file cache still owns the data; resident private copies, compressed blocks and swap slots are content loss. Volatile discard and composed reclamation fail closed when a lease exists without the pager unpin closure.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §13.8 applies purgeable memory to objects without restricting file backing, while §13.3 makes file pages cache-owned. The lease release can only drop the memory object's reference, not the file's contents; private modifications have no file backing and therefore determine the survived result.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 626, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
