import DocKit

/// DocKit conversion of `HK-020` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "HK-020 — Hosted memory-object kernel metadata charges one occupied MemoryObjectRecord, that…", path: "tarwin/decisions/hk/hk-020-hosted-memory-object-kernel-metadata-charges-one-occupied-56b66ad7")
enum DecisionHK020HostedMemoryObjectKernelMetadataCharges56B66AD7 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Hosted memory-object kernel metadata charges one occupied `MemoryObjectRecord`, that object's `MemoryObjectPage` entries (the hosted page-table analog), and one `MemoryComposition.Binding` for handle-named objects to the same sole live process family that owns the backing. Mapping-owned internal objects have no binding. Sharing, IPC transit, or no live family makes the records external, and destroying the object releases the charge exactly when its backing ownership ends. Unused record, entry and binding capacity remains kernel slack.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin §13.13 names page tables and objects as kernel memory charged to the process, but earlier rows covered only backing bytes and object headers. The object record, per-page entries and binding are fixed kernel storage whose lifetime is exactly the memory object's, so they follow the same live-family rule as the backing itself rather than handle-family or creator rules. Alias entries in slices and clones occupy real per-object entries and are charged to their own object's family even though the backing frames are deduplicated before charging.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1003, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
