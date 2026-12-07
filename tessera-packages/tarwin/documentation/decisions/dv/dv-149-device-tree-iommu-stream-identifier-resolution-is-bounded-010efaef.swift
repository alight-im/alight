import DocKit

/// DocKit conversion of `DV-149` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "DV-149 — Device-tree IOMMU stream-identifier resolution is bounded inventory evidence interpreted once at enumeration.", path: "tarwin/decisions/dv/dv-149-device-tree-iommu-stream-identifier-resolution-is-bounded-010efaef")
enum DecisionDV149DeviceTreeIommuStreamIdentifierResolution010EFAEF {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Device-tree IOMMU stream-identifier resolution is bounded inventory evidence interpreted once at enumeration. The inventory carries each node's `#iommu-cells` width beside the raw `iommus`, `iommu-map` and `iommu-map-mask` cells. `FirmwareIommuSet` indexes phandle-carrying translation units whose width is one to four, decodes direct variable-width `iommus` records eagerly per node, treats fixed four-cell nexus rows as input base, unit phandle, output base and length, applies the mask before comparison and takes the output displacement from the masked input. Rows are validated whole before lookup for nonzero length, 32-bit arithmetic, disjoint input coverage and a target that is genuinely a translation unit; malformed direct evidence marks exactly that device, while malformed nexus evidence refuses the whole nexus. Lookup is indexed, a covered requester answers its exact stream identifier, and an uncovered one is untranslated.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Firmware input is untrusted and DMA isolation cannot be guessed. Half-consuming a truncated variable-width record, accepting overlapping rows as first-match routing or following a reference to an ordinary device would manufacture translations firmware never proved, while scanning all rows or units would make enumeration cost depend on unrelated device history. Exact malformed-device and malformed-nexus failure preserves unrelated valid evidence where the binding does, and refuses the ambiguous translation unit where it does not. Tests: `FirmwareIommuMapTests` and the machine-inventory scale evidence.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 206, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
