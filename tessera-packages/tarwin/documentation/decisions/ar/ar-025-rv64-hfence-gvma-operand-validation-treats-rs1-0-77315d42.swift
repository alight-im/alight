import DocKit

/// DocKit conversion of `AR-025` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AR-025 — rv64 HFENCE.GVMA operand validation treats rs1=0 as the architectural all-guest-address…", path: "tarwin/decisions/ar/ar-025-rv64-hfence-gvma-operand-validation-treats-rs1-0-77315d42")
enum DecisionAR025Rv64HfenceGvmaOperandValidationTreats77315D42 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        rv64 `HFENCE.GVMA` operand validation treats rs1=0 as the architectural all-guest-address form for whatever VMID rs2 selects, including one specific nonzero VMID; only zero-zero is the all-VMID broadcast.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The hypervisor extension uses the same address/context operand discipline as `SFENCE.VMA`. Rejecting rs1=0 with a nonzero VMID made the exact per-guest invalidation inexpressible and would have forced retirement paths either to flush every VM or to enumerate pages, violating both isolation cost and the architectural contract.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1355, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
