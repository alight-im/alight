import DocKit

/// DocKit conversion of `OB-085` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "OB-085 — On aarch64 the composition steps at the exception level the kernel runs at: the trap…", path: "tarwin/decisions/ob/ob-085-on-aarch64-the-composition-steps-at-the-exception-129623a4")
enum DecisionOB085OnAarch64TheCompositionStepsAt129623A4 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        On aarch64 the composition steps at the exception level the kernel runs at: the trap return sets `MDSCR_EL1.SS` and `KDE` when the frame it returns with has `PSTATE.SS` set and clears `SS` otherwise, and a kernel at EL2 routes debug exceptions there (`MDCR_EL2.TDE`) with the OS lock open. A write of a break instruction or of the instruction it replaced is followed by the architecture's instruction-cache synchronisation on the writing processor (`dc cvau`, `ic ivau`; `fence.i` on rv64, and there on every other hart through the SBI remote fence), the other processors being held.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        `armStep` changes only the saved register set; whether a return with `PSTATE.SS` steps is the system registers' state, which belongs to the entry code. A processor may execute stale code after a write it did not synchronise.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 475, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
