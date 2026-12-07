import DocKit

/// DocKit conversion of `MM-153` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "MM-153 — User address-space mappings carry an exact-object reverse index: fixed bucket-head…", path: "tarwin/decisions/mm/mm-153-user-address-space-mappings-carry-an-exact-object-c8242576")
enum DecisionMM153UserAddressSpaceMappingsCarryAnC8242576 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        User address-space mappings carry an exact-object reverse index: fixed bucket-head storage is distributed one bucket per mapping slot and survives payload teardown, while active records are doubly linked by kernel-mixed object slot and generation. Mapping insertion, edge splitting, range removal and whole unmapping maintain the chain; object-range occupancy walks only exact matches plus hash collisions and publishes chain-length evidence.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §13.3 object resize must refuse ranges still mapped, while Tarwin's performance rule forbids that check from scanning unrelated mappings or fixed-capacity empty slots. §8.2 forbids implicit allocation, so bucket heads and chain links live in the fixed mapping records. Exact object handles include generation, preventing a recycled slot's stale chain or query from aliasing a new object.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1242, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
