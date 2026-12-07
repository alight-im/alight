import DocKit

/// DocKit conversion of `AR-014` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AR-014 — rv64 exact VMA invalidation accepts only page-aligned addresses canonical for the…", path: "tarwin/decisions/ar/ar-014-rv64-exact-vma-invalidation-accepts-only-page-aligned-a24c8429")
enum DecisionAR014Rv64ExactVmaInvalidationAcceptsOnlyA24C8429 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        rv64 exact VMA invalidation accepts only page-aligned addresses canonical for the selected translation mode, with Sv48 as the default and Sv57 explicit. rs1=0 is the architectural all-addresses form: rs2=0 invalidates every ASID and a nonzero rs2 invalidates that one ASID.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        SFENCE.VMA/SINVAL.VMA name virtual addresses; a non-canonical operand cannot name a translation Tarwin published and its behavior must not depend on implementation treatment. Mode-carrying validation matches AR-009's structural Sv48/Sv57 split while preserving the architectural broadcast and whole-ASID forms.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1336, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
