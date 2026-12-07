import DocKit

/// DocKit conversion of `EX-005` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "EX-005 — DeviceKit calls occupy a separate 0x10100 bank in the shared call index.", path: "tarwin/decisions/ex/ex-005-devicekit-calls-occupy-a-separate-0x10100-bank-in-1b558f54")
enum DecisionEX005DevicekitCallsOccupyASeparate0x101001B558F54 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        DeviceKit calls occupy a separate 0x10100 bank in the shared call index.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Preserve existing train call numbers. See [execution decisions](../tarwin-syscall/decisions.md).
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 312, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
