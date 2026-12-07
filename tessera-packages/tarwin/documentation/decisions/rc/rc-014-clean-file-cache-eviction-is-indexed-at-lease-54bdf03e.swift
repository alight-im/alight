import DocKit

/// DocKit conversion of `RC-014` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "RC-014 — Clean file-cache eviction is indexed at lease-state granularity: each backing entry…", path: "tarwin/decisions/rc/rc-014-clean-file-cache-eviction-is-indexed-at-lease-54bdf03e")
enum DecisionRC014CleanFileCacheEvictionIsIndexed54BDF03E {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Clean file-cache eviction is indexed at lease-state granularity: each backing entry with a file lease is in one intrusive candidate list exactly when the lease is clean, unpinned and owned by that backing entry. Dirty publication, DMA pinning and all lease-release paths reconcile membership at the mutation; eviction revokes the object page’s translations first, then unpins the lease clean and leaves a file-backed hole for a later fault to repin. A translation revocation refusal rotates the entry to the tail rather than removing it or letting it starve the rest.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 13.10 and RC-001 put clean file-backed unified-cache pages between volatile purging and compression, but do not say how the memory manager finds them. Scanning file objects would make pressure work grow with unrelated memory; the lease state already distinguishes exactly what may be dropped. Rotation preserves candidacy because a device translation refusal is a property of that revocation attempt, while constant-time membership evidence lets the pressure planner use the candidate count directly. Tests: `TarwinMMTests/cleanFileLeaseReclaimsBeforeCompressionAndFaultRepins` and the reclamation-order cases in `reclaimOrderingAndCandidateScans`.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2986, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.

        The identifier RC-014 appears 2 times in the markdown ledger; this is occurrence 2 in source order, preserved as a distinct row.
        """#)
    }
}
