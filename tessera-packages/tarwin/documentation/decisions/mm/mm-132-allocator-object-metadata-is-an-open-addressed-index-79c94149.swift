import DocKit

/// DocKit conversion of `MM-132` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "MM-132 — Allocator object metadata is an open-addressed index over the fixed object table, keyed…", path: "tarwin/decisions/mm/mm-132-allocator-object-metadata-is-an-open-addressed-index-79c94149")
enum DecisionMM132AllocatorObjectMetadataIsAnOpen79C94149 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Allocator object metadata is an open-addressed index over the fixed object table, keyed by the avalanche-mixed object pointer. Live slots occupy probe chains; dead counted objects retained by weak references remain pass-through metadata until their final weak release, and cleared slots are reusable tombstones rather than virgin terminators. Lookup, insertion and deletion therefore do not scan unrelated object metadata.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 14.1 makes retain, release, weak operations, reallocation and free pointer-based entry points, while Tarwin's performance rule forbids costs proportional to unrelated live objects. Because §8.2 forbids implicit kernel allocation, the fixed metadata slots themselves must form the index; open addressing uses no payload bytes or side hash allocation, and tombstones preserve probe-chain correctness across reuse and weak-reference lifetime.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1063, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
