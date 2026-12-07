import DocKit

/// DocKit conversion of `EX-006` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "EX-006 — Resource handles carry only Transfer | Inspect; their authority is a boot-created…", path: "tarwin/decisions/ex/ex-006-resource-handles-carry-only-transfer-inspect-their-0008f76d")
enum DecisionEX006ResourceHandlesCarryOnlyTransferInspect0008F76D {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Resource handles carry only `Transfer | Inspect`; their authority is a boot-created singleton-kind registry sealed after resource creation.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 9.4 states singleton intent and tessera.init transfer but not a right mask or registration representation. This is the least-privilege mask that still permits the required one-way transfer, and object-identity registration avoids authority from forgeable user integers.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 586, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
