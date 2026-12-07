import DocKit

/// DocKit conversion of `MM-102` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "MM-102 — A pager-equipped memory context can decommit shared file pages by obtaining exclusive…", path: "tarwin/decisions/mm/mm-102-a-pager-equipped-memory-context-can-decommit-shared-1ec87d52")
enum DecisionMM102APagerEquippedMemoryContextCan1EC87D52 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A pager-equipped memory context can decommit shared file pages by obtaining exclusive writable leases for the full range, zeroing them, and releasing them dirty. Failed lease acquisition leaves contents unchanged and any acquired leases owned by the object. The pagerless context continues to fail closed; translation revocation remains the composition's responsibility before backing release.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Shared file mappings write through to the file, and dropping a lease alone does not make later reads zero. Exclusive pager leases preserve the file cache's ownership and writeback rules, while preflight avoids zeroing earlier pages before a later lease failure.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 822, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
