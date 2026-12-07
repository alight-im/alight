import DocKit

/// DocKit conversion of `HV-036` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "HV-036 — rv64 nested stage-one translation exposes Zicfiss shadow-stack memory only through…", path: "tarwin/decisions/hv/hv-036-rv64-nested-stage-one-translation-exposes-zicfiss-shadow-cf71c945")
enum DecisionHV036Rv64NestedStageOneTranslationExposesCF71C945 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        rv64 nested stage-one translation exposes Zicfiss shadow-stack memory only through explicit control evidence: bit 18 of the nested stage-one description is the guest hypervisor's shadow-stack exposure, with higher bits reserved. Without that evidence the write-without-read leaf encoding is reserved. With it, `R=0/W=1/X=0` at the 4 KiB leaf is shadow-stack memory: ordinary reads are legal, ordinary writes and instruction fetches fault, and no TVISA access is a shadow-stack store. Write-only with execute or above the leaf remains reserved in every regime.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The RISC-V encoding is context-dependent architectural state, not a permission bit pattern the nested walker may guess. Treating it as a shadow-stack page without Zicfiss evidence would accept reserved translation state; treating it as ordinary write permission would let guest data writes violate the shadow-stack contract, while refusing ordinary reads would invent a restriction the architecture does not have. The explicit configuration bit keeps the machine contract fail-closed and versioned. Tests: exact read/write/execute outcomes and accessed/dirty behavior with exposure, reserved refusal without it, malformed-configuration refusal.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 23, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
