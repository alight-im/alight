import DocKit

/// DocKit conversion of `MM-015` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "MM-015 — Shared virtual addressing uses one active binding per device/process pair, keyed for…", path: "tarwin/decisions/mm/mm-015-shared-virtual-addressing-uses-one-active-binding-per-8c9a858f")
enum DecisionMM015SharedVirtualAddressingUsesOneActive8C9A858F {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Shared virtual addressing uses one active binding per device/process pair, keyed for device requests by device and PASID. Unbind is published only after a synchronous device invalidation acknowledgment; PRI and ATS requests use the same `UserAddressSpace.lookup` permission decision as CPU faults.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 13.12 requires process page-table binding and fault-equivalent device requests but not the host-model identity or teardown rule. A unique binding prevents ambiguous PASID ownership, and acknowledged invalidation follows the no-deferred-IOMMU-invalidation rule of section 19.4.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 606, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
