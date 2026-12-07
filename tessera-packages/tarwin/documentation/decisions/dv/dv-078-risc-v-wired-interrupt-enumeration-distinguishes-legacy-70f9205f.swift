import DocKit

/// DocKit conversion of `DV-078` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "DV-078 — RISC-V wired-interrupt enumeration distinguishes legacy PLIC from Tarwin's required AIA APLIC.", path: "tarwin/decisions/dv/dv-078-risc-v-wired-interrupt-enumeration-distinguishes-legacy-70f9205f")
enum DecisionDV078RiscVWiredInterruptEnumerationDistinguishes70F9205F {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        RISC-V wired-interrupt enumeration distinguishes legacy PLIC from Tarwin's required AIA APLIC. An exact `riscv,aplic` compatible string identifies the latter; its controller specifier width is exactly two cells, `riscv,num-sources` is mandatory and bounded to the architectural 1...1023, and a client specifier is `<source flags>` with a nonzero source no greater than that domain's implemented count. Flags admit exactly rising edge, falling edge, high level or low level in bits 3...0 and reject every reserved bit rather than masking it away. Direct versus MSI delivery mode, child-domain delegation, hart indexes and IMSIC routing remain controller-owner composition evidence.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin.md §18.1 requires AIA/APLIC for rv64 wired interrupts. The APLIC device-tree binding fixes the two-cell width and mandatory per-domain source count, but does not make Tarwin's reserved-bit policy explicit. Linux tolerates unknown flag bits by masking them because its ABI must evolve; Tarwin firmware inventory is authority for kernel routing, and dropping reserved bits could turn a future or malformed specifier into a different trigger. The implemented-count check is per-domain because APLIC child domains need not implement the architectural maximum. Mode selection and delegation are intentionally outside generic decoding because they program the controller rather than describe what a client device can assert.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1689, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
