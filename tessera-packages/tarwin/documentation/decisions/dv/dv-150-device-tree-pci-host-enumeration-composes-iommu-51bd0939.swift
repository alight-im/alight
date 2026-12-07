import DocKit

/// DocKit conversion of `DV-150` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "DV-150 — Device-tree PCI host enumeration composes IOMMU translation evidence into machine inventory.", path: "tarwin/decisions/dv/dv-150-device-tree-pci-host-enumeration-composes-iommu-51bd0939")
enum DecisionDV150DeviceTreePciHostEnumerationComposes51BD0939 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Device-tree PCI host enumeration composes IOMMU translation evidence into machine inventory. A `pci-host-ecam-generic` node is admitted only as the binding's `device_type = "pci"` shape with three child address cells, two size cells, exact optional two-cell `bus-range` and `linux,pci-domain` fields, and validated non-overlapping memory rows of `ranges`; I/O rows are validated but never become memory windows, and a host with no memory window, ambiguous translation or an `iommu-map` the resolver cannot produce is not enumerated. `MachinePciHost(deviceTree:source:iommus:)` carries `.none` when the host affirmatively has no `iommu-map`, or the resolved nexus when it has one. During ECAM inventory the function's bus/device/function requester is translated once per host: requesters arriving under one stream identifier are aliases in the same inseparable group, stream numbers are scoped to their translation unit, a requester outside every row has no coverage, malformed rows uncover the whole host, and one uncovered member uncovers its whole hardware group. A group-less inventory node is still listed with its resources but can never receive a slot.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin section 19 makes DMA isolation a precondition of device authority, while the PCI device-tree binding leaves the composition of `iommu-map` evidence, requester derivation and group formation to the platform. Treating absent coverage as affirmative evidence rather than unknown keeps enumeration deterministic: a tree with no translation unit cannot legitimately hand functions behind that host to drivers, and guessing isolation from ACS alone would miss requesters firmware deliberately delivers as one stream. Group-less but listed devices preserve diagnostic evidence without allowing identity DMA or a slot for half of an inseparable multifunction group. Tests: `MachineInventoryTests` device-tree host, shared-stream, distinct-unit, uncovered-member, malformed-map and no-unit cases.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 202, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
