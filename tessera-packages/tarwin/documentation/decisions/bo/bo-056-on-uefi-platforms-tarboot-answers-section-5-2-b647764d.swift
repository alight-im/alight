import DocKit

/// DocKit conversion of `BO-056` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "BO-056 — On UEFI platforms tarboot answers section 5.2's \"IOMMU covering all DMA-capable…", path: "tarwin/decisions/bo/bo-056-on-uefi-platforms-tarboot-answers-section-5-2-b647764d")
enum DecisionBO056OnUefiPlatformsTarbootAnswersSectionB647764D {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        On UEFI platforms tarboot answers section 5.2's "IOMMU covering all DMA-capable devices" from ACPI alone (`tarboot/Sources/Tarboot/FirmwareIOMMU.swift`): DMAR covers when every PCI segment group in MCFG has a DRHD with INCLUDE_PCI_ALL and a nonzero register base; IVRS when every segment has an IVHD whose entries select all devices or one range from device 0 to 0xffff; IORT when at least one device node exists, every named component maps to an SMMU and every root complex maps requester IDs 0 to 0xffff contiguously to SMMUs. A malformed, truncated or checksum-failing table, a missing MCFG (DMAR, IVRS), or any mapping that reaches an ITS group directly is no coverage.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The spec states the requirement and not how a loader establishes it. ACPI is the only description present before the kernel runs, and a refusal on doubt keeps a partly covered machine from being admitted; device-scoped DRHDs without an include-all unit cannot be proven complete without enumerating the buses, which tarboot does not do.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1743, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
