import DocKit

/// DocKit conversion of `SE-007` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "SE-007 — Admit a device to a driver only with interrupt remapping active and, when the device is…", path: "tarwin/decisions/se/se-007-admit-a-device-to-a-driver-only-with-1178961f")
enum DecisionSE007AdmitADeviceToADriver1178961F {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Admit a device to a driver only with interrupt remapping active and, when the device is DMA-capable, with its own IOMMU coverage established. Non-DMA devices do not need DMA translation but are never exempt from interrupt remapping.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 5.2 makes IOMMU coverage mandatory for every DMA-capable device and TW-011 makes interrupt remapping mandatory, while neither creates a DMA translation requirement for a device that cannot perform DMA. This is the narrow per-device grant boundary; enumeration evidence remains the device package's responsibility.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 505, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
