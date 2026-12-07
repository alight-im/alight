import DocKit

/// DocKit conversion of `MM-055` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "MM-055 — Register-based VT-d IOTLB invalidation constructs validated operand pairs with…", path: "tarwin/decisions/mm/mm-055-register-based-vt-d-iotlb-invalidation-constructs-8183a6e1")
enum DecisionMM055RegisterBasedVtDIotlbInvalidation8183A6E1 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Register-based VT-d IOTLB invalidation constructs validated operand pairs with page-selective granularity for single leaf retirement (IVA before IOTLB, address-mask aligned and aperture-contained), domain-selective at teardown, and global at boot or recovery only. On aarch64 and rv64 the device translation walk shares the stage-2 table formats, so IOTLB invalidation reuses the MM-053 stage-2 operands; explicit SMMU command-queue or platform IOMMU command construction is a hardware-profile dependency outside this surface.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Page-selective invalidation is the exact form for one device mapping and the only granularity DMA retirement ever needs per leaf; the narrowest exact invalidation rule of MM-052 applies to device translation unchanged. Sharing stage-2 operands on aarch64/rv64 follows because the model gives devices the same guest-physical walk; inventing command-queue encodings beyond the validated register interface would exceed what the platform validation covers.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 646, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
