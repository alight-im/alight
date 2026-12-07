import DocKit

/// DocKit conversion of `MM-119` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "MM-119 — Process residentBytes accounting counts exclusive resident frames only, deduplicated by…", path: "tarwin/decisions/mm/mm-119-process-residentbytes-accounting-counts-exclusive-resident-54b0a754")
enum DecisionMM119ProcessResidentbytesAccountingCountsExclusiveResident54B0A754 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Process `residentBytes` accounting counts exclusive resident frames only, deduplicated by object page across overlapping mappings in one address space. File leases, clone-shared frames, compressed blocks, swap slots and holes contribute zero; shared slices resolve to their backing entry before the exclusivity check. This supersedes the committed-window sum in MM-072.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin §13.13 defines footprint as resident private memory. Summing committed classifications counted shared file cache memory and duplicated the same frame once per alias, inflating both ProcessInfo and jetsam input; physical memory must be counted once per process and only while exclusively owned.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 852, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
