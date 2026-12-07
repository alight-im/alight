import DocKit

/// DocKit conversion of `MM-044` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "MM-044 — Large-allocation guard extents are zero-canaries in the logical model: allocation…", path: "tarwin/decisions/mm/mm-044-large-allocation-guard-extents-are-zero-canaries-in-56426eb7")
enum DecisionMM044LargeAllocationGuardExtentsAreZero56426EB7 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Large-allocation guard extents are zero-canaries in the logical model: allocation zeroes both page-sized guard regions, and `guardsValidate` scans them for any nonzero write. Actual unmapped-guard protection remains architecture-layer work.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §14.4 requires guard pages around individually mapped large allocations. In the caller-owned-memory logical model there is no paging, so arithmetic-only validation detected nothing; zero-canaries are the strongest evidence available without inventing a protection mechanism the memory manager does not own.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 635, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
