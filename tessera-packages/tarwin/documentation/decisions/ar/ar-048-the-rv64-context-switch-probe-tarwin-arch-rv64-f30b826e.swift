import DocKit

/// DocKit conversion of `AR-048` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AR-048 — The rv64 context-switch probe (tarwin-arch-rv64/tests/ContextSwitchProbe) runs the real…", path: "tarwin/decisions/ar/ar-048-the-rv64-context-switch-probe-tarwin-arch-rv64-f30b826e")
enum DecisionAR048TheRv64ContextSwitchProbeTarwinF30B826E {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The rv64 context-switch probe (`tarwin-arch-rv64/tests/ContextSwitchProbe`) runs the real `tarwin_rv64_context_init` and `tarwin_rv64_context_switch` on QEMU with the integer and floating-point paths executing natively and the vector and Zicfiss instructions performed by a harness trap handler against an in-memory register file (VLEN 128); an instruction the handler does not recognise fails the run. The thread that is running when the first switch happens also has its block prepared by `tarwin_rv64_context_init`, because the switch refuses a block that does not record the hart's `vlenb`.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 8 requires the context switch to carry all ordinary execution state, and on rv64 that includes the vector registers and the shadow-stack pointer (12.10, 8.4). The QEMU available to the build (6.2) implements neither ratified RVV 1.0 nor Zicfiss, so without the handler the switch could not execute at all and the rv64 switch had no execution test, unlike aarch64 and x64. Emulating only the missing instructions keeps every instruction of the real object in the run, and refusing unknown encodings means a changed sequence cannot pass unexamined. On an emulator or machine with both extensions the handler is never entered and the same probe runs natively. The handler also performs `sspush ra`, `sspopchk ra` (refusing a word that differs) and `ssamoswap.d` since AR-058; the switch on a hart that has Zicfiss is executed by `tests/ControlFlowProbe` (AR-059).
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2162, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
