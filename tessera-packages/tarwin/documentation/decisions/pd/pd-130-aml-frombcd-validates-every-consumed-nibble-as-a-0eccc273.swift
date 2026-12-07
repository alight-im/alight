import DocKit

/// DocKit conversion of `PD-130` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PD-130 — AML FromBCD validates every consumed nibble as a decimal digit, and ToBCD is defined…", path: "tarwin/decisions/pd/pd-130-aml-frombcd-validates-every-consumed-nibble-as-a-0eccc273")
enum DecisionPD130AmlFrombcdValidatesEveryConsumedNibble0ECCC273 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        AML `FromBCD` validates every consumed nibble as a decimal digit, and `ToBCD` is defined only while the decimal digits fit the definition table's integer width (eight digits for revision 1, sixteen for revision 2 and later). Either failure is `AMLError.numericOverflow` before the operator's target is written.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        ACPI 6.4 and ACPICA treat a non-decimal BCD nibble and decimal overflow as numeric-overflow errors; truncating them would publish a different time or device number than firmware wrote. Width matters because a 32-bit table cannot represent every decimal value its integer range can hold in BCD. Test `InterpreterTests.testBCDConversionsFollowTheTableWidthAndRejectBadDigits`.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2835, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
