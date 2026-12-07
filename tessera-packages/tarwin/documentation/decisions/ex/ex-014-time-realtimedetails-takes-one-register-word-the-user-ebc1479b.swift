import DocKit

/// DocKit conversion of `EX-014` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "EX-014 — Time.realtimeDetails takes one register word: the user address of the 32-byte output…", path: "tarwin/decisions/ex/ex-014-time-realtimedetails-takes-one-register-word-the-user-ebc1479b")
enum DecisionEX014TimeRealtimedetailsTakesOneRegisterWordEBC1479B {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `Time.realtimeDetails` takes one register word: the user address of the 32-byte output, which must be 8-aligned, in range and writable. `Time.resolution` returns the clock resolution in result0. An unavailable clock is BadState (23), matching `Time.read`.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        RealtimeDetails is 32 bytes, too large for the two result registers, so it follows the object-info output-pointer pattern. Alignment and in-range validation precede any write.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 696, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
