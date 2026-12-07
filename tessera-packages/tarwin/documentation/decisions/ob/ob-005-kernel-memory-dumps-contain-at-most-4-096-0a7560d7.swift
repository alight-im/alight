import DocKit

/// DocKit conversion of `OB-005` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "OB-005 — Kernel memory dumps contain at most 4,096 sorted, disjoint extents in a commit-last…", path: "tarwin/decisions/ob/ob-005-kernel-memory-dumps-contain-at-most-4-096-0a7560d7")
enum DecisionOB005KernelMemoryDumpsContainAtMost0A7560D7 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Kernel memory dumps contain at most 4,096 sorted, disjoint extents in a commit-last polled-partition stream: extent table, contiguous payload, CRC32 and final commit. Capacity and layout are preflighted before the first write. The stream encoding is superseded by the block format of OB-063 (`tarwin-trace/decisions.md`).
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 28.4 requires full dumps but no partition encoding. Bounding the table keeps validation finite, while preflight and commit-last prevent a partial new dump from being accepted as evidence.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 395, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
