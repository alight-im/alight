import DocKit

/// DocKit conversion of `MM-072` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "MM-072 — User address-space memory accounting is a query-time aggregation, never incremental…", path: "tarwin/decisions/mm/mm-072-user-address-space-memory-accounting-is-a-query-c70208ad")
enum DecisionMM072UserAddressSpaceMemoryAccountingIsC70208AD {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        User address-space memory accounting is a query-time aggregation, never incremental state: mappedBytes sums active mapping extents excluding guard pages, and reservations count in neither total because they own no object bytes; residentBytes sums the object space's committed classification over each mapping window, so a process total is exactly the sum of the MappingInfo.committed values its own mappings report.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §13.13 makes resident memory process-visible through footprint and LibTessera ProcessInfo, but backing state transitions (fault, commit, decommit, compression, swap, discard) happen per object entry, not per mapping. Recomputing from the mapping records and the object space at query time is the only composition that cannot silently desynchronize from per-mapping truth; incremental per-space counters would need a hook on every backing transition of every aliased object.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 792, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
