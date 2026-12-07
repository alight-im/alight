import DocKit

/// DocKit conversion of `AR-003` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AR-003 — An rv64 machine context's shadow field is the literal supervisor shadow-stack pointer.", path: "tarwin/decisions/ar/ar-003-an-rv64-machine-context-s-shadow-field-is-60b5d4e0")
enum DecisionAR003AnRv64MachineContextSShadow60B5D4E0 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        An rv64 machine context's shadow field is the literal supervisor shadow-stack pointer. Context switch saves and restores it through the Zicfiss `ssp` CSR and requires nonzero 8-byte alignment. A new thread's initial value is the address of one prepared shadow-stack word containing the thread-entry return address, which the switch pops and checks exactly like a suspended thread's true return word (the instructions that do so are AR-058).
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Zicfiss makes the `ssp` CSR writable in supervisor mode when shadow stacks are active, so no x64-style restore-token dance is needed. Treating the value as the SSP itself avoids a second token format and lets alignment fail before the first unbalanced return.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1315, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
