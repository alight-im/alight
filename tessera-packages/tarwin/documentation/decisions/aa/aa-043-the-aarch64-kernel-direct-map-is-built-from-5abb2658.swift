import DocKit

/// DocKit conversion of `AA-043` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AA-043 — The aarch64 kernel direct map is built from 32 MiB level-two block descriptors…", path: "tarwin/decisions/aa/aa-043-the-aarch64-kernel-direct-map-is-built-from-5abb2658")
enum DecisionAA043TheAarch64KernelDirectMapIs5ABB2658 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The aarch64 kernel direct map is built from 32 MiB level-two block descriptors: `ArmKernelTranslation.insertDirectMap(virtual:physical:byteCount:tagged:)` maps a 32 MiB-aligned physical extent, all or nothing, at one 16 KiB level-two table per 64 GiB. `armStageOneDescriptorKind` classifies a block encoding at level one as reserved, so no live edit can produce one. 64 GiB level-one blocks are used only by a FEAT_LPA2 translation regime (TCR_ELx.DS set, 52-bit descriptor format), which AA-059 programs; the statements here describe the 48-bit format.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 13.2 lists 64 GiB blocks for the direct map. With the 16 KiB granule the architecture defines a level-one block only when TCR_ELx.DS is 1 (FEAT_LPA2); in the 48-bit format that `ArmEL2TranslationConfiguration` programs the encoding is reserved and the walker faults on it, so the direct map of AA-035 could not be used on the mandatory baseline of section 5.1, where FEAT_LPA2 is optional. Level-two blocks are valid on every conforming CPU. The table cost is 16 KiB per 64 GiB (0.00002% of the memory mapped) and one TLB entry covers 32 MiB instead of 64 GiB. `tests/LiveTranslationProbe/run.sh` runs the blocks on a walker.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1510, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
