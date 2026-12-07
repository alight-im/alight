import DocKit

/// DocKit conversion of `AR-024` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AR-024 — rv64 system-call result publication advances sepc by exactly four bytes as part of the…", path: "tarwin/decisions/ar/ar-024-rv64-system-call-result-publication-advances-sepc-by-ba34ebf4")
enum DecisionAR024Rv64SystemCallResultPublicationAdvancesBA34EBF4 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        rv64 system-call result publication advances `sepc` by exactly four bytes as part of the same bounded mutation that writes a0...a3. The architecture leaves `sepc` on the `ecall` instruction, unlike x64 `syscall` (whose RCX is already the next instruction), so result publication—not every dispatcher call site—owns the single completion step.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 10.2 defines the rv64 result registers but does not restate the trap-return PC rule. Making `setCallResults` merely write results would require every caller to remember a second architecture-specific mutation; omitting it re-executes the same `ecall` forever. Keeping the PC update in the syscall-result boundary makes the portable dispatcher correct by construction while leaving non-syscall trap repair outside this interface.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1354, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
