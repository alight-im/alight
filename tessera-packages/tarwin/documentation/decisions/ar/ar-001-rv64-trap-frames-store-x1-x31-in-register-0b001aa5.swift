import DocKit

/// DocKit conversion of `AR-001` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AR-001 — rv64 trap frames store x1...x31 in register-number order at (xN - 1) * 8, followed by…", path: "tarwin/decisions/ar/ar-001-rv64-trap-frames-store-x1-x31-in-register-0b001aa5")
enum DecisionAR001Rv64TrapFramesStoreX1X310B001AA5 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        rv64 trap frames store x1...x31 in register-number order at `(xN - 1) * 8`, followed by `sepc`, `sstatus`, `scause`, `stval`, `fcsr`, the entry user/kernel bit and all 32 double-precision FP registers; allocation is rounded to 560 bytes.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 18 requires complete architectural state but not a frame encoding. Register-number order makes assembly and Swift indexing mechanically checkable, while eager F0-F31 state matches the kernel's no-lazy-user-state rule.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1313, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
