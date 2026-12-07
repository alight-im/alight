import DocKit

/// DocKit conversion of `MM-158` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "MM-158 — Process footprint accounting traverses the address space's active mapping AVL twice…", path: "tarwin/decisions/mm/mm-158-process-footprint-accounting-traverses-the-address-space-s-6ade88f9")
enum DecisionMM158ProcessFootprintAccountingTraversesTheAddress6ADE88F9 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Process footprint accounting traverses the address space's active mapping AVL twice inorder: once to mark and count private resident object pages and once to clear those transient marks. The index publishes the number of live nodes visited as conformance evidence; inactive fixed mapping slots are never inspected.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §13.13 makes footprint a per-process accounting operation, while Tarwin's performance rule forbids that operation from costing more because a fixed mapping table once held unrelated or since-removed mappings. The traversal is necessarily proportional to live mappings and mapped pages, but two passes are sufficient because every mark set in the first pass is cleared before return; no per-pass allocation or generation table is needed. AVL depth is the static recursion bound required by §8.3.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1247, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
