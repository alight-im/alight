import DocKit

/// DocKit conversion of `PN-030` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PN-030 — Where interrupts are masked by priority (aarch64 pseudo-NMI), the maskable stop request…", path: "tarwin/decisions/pn/pn-030-where-interrupts-are-masked-by-priority-aarch64-pseudo-0a7772e9")
enum DecisionPN030WhereInterruptsAreMaskedByPriority0A7772E9 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Where interrupts are masked by priority (aarch64 pseudo-NMI), the maskable stop request and the forced stop are two interrupts at different priorities, the forced one above the mask kernel code runs with; the timer interrupt that drives the lockup checks is maskable. `tests/LivePanicProbe` composes `PanicPlatform` this way on a GICv3 and shows a CPU that has masked interrupts being found by its neighbour, stopped and captured.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §30.2 item 2 allows "NMIs or pseudo-NMIs". A stalled CPU's own timer cannot report it, so the check runs on another CPU and the stop must use a priority the stall cannot mask.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2794, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
