import DocKit

/// DocKit conversion of `AR-018` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AR-018 — rv64 scause decoding keeps the interrupt bit in bit 63 and the complete unknown-code space representable.", path: "tarwin/decisions/ar/ar-018-rv64-scause-decoding-keeps-the-interrupt-bit-in-929cadf1")
enum DecisionAR018Rv64ScauseDecodingKeepsTheInterrupt929CADF1 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        rv64 `scause` decoding keeps the interrupt bit in bit 63 and the complete unknown-code space representable. Page faults are exactly exception codes 12, 13 and 15; access faults are physical/device errors rather than demand paging; Zicfiss/Zicfilp failures remain software-check cause 18 whose typed meaning comes from `stval`.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 18.4 requires user faults, expected kernel copy faults and panics to be distinguished exactly. RISC-V uses one cause register for synchronous exceptions and interrupts, so collapsing unknown or access-fault codes into page faults would misdispatch both memory resolution and control-flow-integrity violations.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1344, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
