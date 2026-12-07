import DocKit

/// DocKit conversion of `AR-070` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AR-070 — rv64 kernel-debug classification separates the architectural environment-break…", path: "tarwin/decisions/ar/ar-070-rv64-kernel-debug-classification-separates-the-c58b81c8")
enum DecisionAR070Rv64KernelDebugClassificationSeparatesTheC58B81C8 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        rv64 kernel-debug classification separates the architectural environment-break encodings from trigger evidence (`tarwin-arch-rv64/Sources/TarwinArchRv64/KernelDebug.swift`). `rv64KernelDebugTrap` accepts cause 3 only from kernel execution with an even, canonical kernel-half `sepc`; `ebreak` and `c.ebreak` are `.breakInstruction` with exact lengths, and other encodings are `.trigger` with `stval` preserved. User breakpoints, other causes and impossible program counters return nil so ordinary release dispatch is unchanged. The composition supplies the instruction word; S-mode cannot read machine-mode trigger CSRs, so hit bits and trigger identity are not invented.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 28.5 requires kernel debugging but does not specify rv64 break classification. RISC-V cause 3 covers environment-break instructions and trigger matches; exact instruction decode is the only supervisor-mode evidence separating them without fabricating trigger state. Tests cover both lengths, trailing bits, trigger `stval`, user/cause/alignment/canonical-half refusal, the Sv57 boundary and unchanged ordinary dispatch.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2877, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
