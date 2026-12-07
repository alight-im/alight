import DocKit

/// DocKit conversion of `MM-133` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "MM-133 — Job kernel-memory charge lookup is an open-addressed index over the fixed charge-slot…", path: "tarwin/decisions/mm/mm-133-job-kernel-memory-charge-lookup-is-an-open-0dab5199")
enum DecisionMM133JobKernelMemoryChargeLookupIs0DAB5199 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Job kernel-memory charge lookup is an open-addressed index over the fixed charge-slot table, keyed by the avalanche-mixed nonzero job identifier. Zero-balance removals become reusable tombstones, never virgin probe terminators, so exact charge and uncharge operations do not scan unrelated jobs.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 14.5 charges every kernel allocation to the job on whose behalf it is made. That charging occurs on allocator entry points, where Tarwin's performance rule forbids a scan over all jobs; because §8.2 forbids implicit allocation, the fixed caller-owned charge slots themselves provide the hash table and deletion must preserve probe chains.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1064, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
