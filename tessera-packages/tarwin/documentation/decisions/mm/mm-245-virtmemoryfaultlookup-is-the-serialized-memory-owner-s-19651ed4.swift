import DocKit

/// DocKit conversion of `MM-245` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "MM-245 — virtMemoryFaultLookup is the serialized memory owner's exact fault-mapping snapshot for one user address.", path: "tarwin/decisions/mm/mm-245-virtmemoryfaultlookup-is-the-serialized-memory-owner-s-19651ed4")
enum DecisionMM245VirtmemoryfaultlookupIsTheSerializedMemoryOwner19651ED4 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `virtMemoryFaultLookup` is the serialized memory owner's exact fault-mapping snapshot for one user address. In one serialized instant it joins the address space's mapping extent, protection, guard classification and mapping epoch with the object space's live backing identity, shared aliases already resolved; resident frames, compressed blocks, swap generations and pager leases key into distinct typed backing namespaces, while demand-zero and file holes carry deterministic per-object/page placeholder keys because they have no storage to hand off. Pager-lease token, physical address, writability and dirtiness, object cache policy, backing exclusivity and compressed/swap tag state travel with the snapshot. Large-page evidence is produced by the address space's own promotion proof rather than a second population scan, and the mapping epoch that publication must still match after backing I/O re-enters is the same snapshot's evidence.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 13.5 fault handling leaves the memory owner's serialization for backing I/O, so a fault plan based on independent or stale reads could revoke or publish the wrong storage after sharing, compression, swap reissue or eviction. Exact typed backing keys make one frame, compressed slot, swap generation or pager lease unmistakable across namespaces and object aliases; hole placeholders exist only because coordination records require valid keys even where no storage handoff is possible. The single mapping epoch closes the race between classification and publication without scanning the address space again. Tests: `VirtMemorySnapshotTests`.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 205, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
