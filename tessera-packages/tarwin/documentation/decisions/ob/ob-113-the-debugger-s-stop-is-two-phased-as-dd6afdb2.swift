import DocKit

/// DocKit conversion of `OB-113` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "OB-113 — The debugger's stop is two-phased, as the panic path's is (PN-007): stopAll gives the…", path: "tarwin/decisions/ob/ob-113-the-debugger-s-stop-is-two-phased-as-dd6afdb2")
enum DecisionOB113TheDebuggerSStopIsTwoDD6AFDB2 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The debugger's stop is two-phased, as the panic path's is (PN-007): `stopAll` gives the maskable signal the composition's first budget, then interrupts once through `force` — the composition's non-maskable signal — every processor whose state word is still untouched, and waits the second budget `forceWait`. A processor that answers neither still fails the whole stop and withdraws it; there is no partly stopped machine. A composition without a non-maskable signal passes no `force` and the first budget is the whole wait. Entry into `hold` is one compare-and-exchange of the processor's state word from zero to the stop's generation with the top bit set for the span of the register copy, then the plain generation once the copy ends: the first entrant owns the slot, the entry the non-maskable signal can race with the maskable one's is refused instead of counting the processor twice or overwriting the first entry's interrupted registers, and no reader ever takes a half-written register set for a held processor's.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        A processor running with its interrupts masked is the case a debugger exists for, yet the board's single maskable signal could never stop one: the stop failed whole, exactly when its evidence mattered most. The escalation needs the atomic entry because forcing a processor whose maskable entry is already copying its registers would otherwise enter it twice — double-counting it in `parked` and replacing the interrupted state the record exists to preserve with the interruption's own. Refusing the second entry is fail-closed: the worst outcome of the race is a spurious stop failure, never false evidence.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 214, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
