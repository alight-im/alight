import DocKit

/// DocKit conversion of `PW-003` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PW-003 — The power shared page stores the 64-byte LibTessera PowerInfo record at bytes 0...63…", path: "tarwin/decisions/pw/pw-003-the-power-shared-page-stores-the-64-byte-8fd1fecd")
enum DecisionPW003ThePowerSharedPageStoresThe8FD1FECD {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The power shared page stores the 64-byte LibTessera PowerInfo record at bytes 0...63 and a kernel refresh sequence word at bytes 64...71; bytes 72...4095 remain zero. Publication is odd-sequence, ordered fields, even-sequence, then notification. Readers retry a torn sequence at most eight times and reject out-of-range field values.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Power.read is trapless, but neither LibTessera nor Tarwin specifies how a client knows a 64-byte shared-page refresh is complete. A sequence immediately after the ABI record preserves that record exactly while providing single-writer/multi-reader consistency in the pinned page already required for the trapless interface.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1097, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
