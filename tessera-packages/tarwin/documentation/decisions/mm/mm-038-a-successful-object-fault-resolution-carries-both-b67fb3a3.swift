import DocKit

/// DocKit conversion of `MM-038` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "MM-038 — A successful object fault resolution carries both translation permission and the…", path: "tarwin/decisions/mm/mm-038-a-successful-object-fault-resolution-carries-both-b67fb3a3")
enum DecisionMM038ASuccessfulObjectFaultResolutionCarriesB67FB3A3 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A successful object fault resolution carries both translation permission and the object's current cache policy. An exception carries no translation and therefore uses the default write-back value only as inert data. The memory manager supplies the attribute at publication; invalidating or rewriting an already published translation remains architecture-layer work.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §13.3 makes cache policy an object operation, but §13.4 leaves page-table writes and TLB invalidation to the architecture layer. Carrying the live policy with the fault result is the narrow composition boundary: it prevents mapping-time snapshots from going stale without giving the object manager ownership of CPU page tables.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 629, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
