import DocKit

/// DocKit conversion of `DV-018` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "DV-018 — Device-tree platform inventory consists of enabled non-root nodes with a compatible string list.", path: "tarwin/decisions/dv/dv-018-device-tree-platform-inventory-consists-of-enabled-non-2e4f0a2c")
enum DecisionDV018DeviceTreePlatformInventoryConsistsOf2E4F0A2C {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Device-tree platform inventory consists of enabled non-root nodes with a compatible string list. Node and parent identities are boot-local offsets in the immutable FDT, never stable cross-boot identities; `reg` entries are translated to root physical space, while interrupt, power and IOMMU phandle-and-cell properties are preserved as raw immutable bytes for their trusted owners rather than interpreted in the inventory parser. `#address-cells`, `#size-cells` and `interrupt-parent` are per-node as DTSpec requires (never inherited), defaulting to 2 and 1 only when absent at that node; an explicitly empty `ranges` property is the device-tree identity translation while an absent one is no translation. Inventory parsing is bounded at 4,096 nodes, depth 64, 64 register entries per node and 256 ranges entries per translation, and overlapping translated MMIO apertures anywhere in the enabled inventory reject the whole snapshot.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin §19.1 requires firmware enumeration but does not define its kernel-internal representation. FDT offsets are the only collision-free identities present in one immutable boot tree, while binding-specific cells have no meaning until the interrupt-controller, platform-service and IOMMU owners decode them. The bounds make malformed firmware parsing cost explicit, and non-overlap is required before separate slots can receive exclusive MMIO apertures.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1126, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
