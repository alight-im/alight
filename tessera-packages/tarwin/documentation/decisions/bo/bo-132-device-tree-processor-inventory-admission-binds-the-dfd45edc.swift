import DocKit

/// DocKit conversion of `BO-132` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "BO-132 — Device-tree processor inventory admission binds the complete flattened tree to the…", path: "tarwin/decisions/bo/bo-132-device-tree-processor-inventory-admission-binds-the-dfd45edc")
enum DecisionBO132DeviceTreeProcessorInventoryAdmissionBindsDFD45EDC {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Device-tree processor inventory admission binds the complete flattened tree to the immutable handoff memory ownership evidence before the inventory artifact exists. The checked parser returns the exact consumed tree byte count as part of its evidence rather than re-reading the mutable header a second time, and `EarlyBootComposition.admitDeviceTreeProcessorInventory` requires the same pinned memory-map bytes at the immutable block's admitted map address before binding. The binder rewalks every descriptor rather than trusting an earlier parse: short bytes are substitution evidence, malformed or incomplete bytes are mutation evidence, any overlap of the complete tree with allocator-usable memory is terminal before coverage questions, and incomplete coverage is exact non-allocator backing evidence. Inventory parsing remains one pass over the immutable root discovered from the handoff, and composition state changes only after both inventory validation and ownership validation succeed.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Processor publication can never treat allocator-owned or unbacked firmware bytes as immutable CPU evidence: the device tree is the machine's CPU inventory, so its bytes must be proven immutable before the inventory artifact exists rather than re-read from memory the allocator may since have reused (DTSpec v0.4 §5, with BO-110).
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 126, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
