import DocKit

/// DocKit conversion of `PN-034` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PN-034 — A kernel frame whose stack guard changed (§25.2) panics as TARWIN-P0003 with its own…", path: "tarwin/decisions/pn/pn-034-a-kernel-frame-whose-stack-guard-changed-25-a37947c3")
enum DecisionPN034AKernelFrameWhoseStackGuardA37947C3 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A kernel frame whose stack guard changed (§25.2) panics as `TARWIN-P0003` with its own reason (13, `stackGuard`), raised by `tarwin_stack_check_failed`, the symbol the stack protector's `__stack_chk_fail` calls. The cause carries the CPU and no program counter; the capture's backtrace starts in the failing frame. The entry halts rather than return.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §35: `TARWIN-P0003` is kernel memory corruption. The compiler's failure call passes nothing, and the frame's saved return address is exactly what cannot be trusted. Returning would resume in a frame known to be corrupt.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2798, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
