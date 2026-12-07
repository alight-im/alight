import DocKit

/// DocKit conversion of `TS-129` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "TS-129 — A CPU is brought into the clocks only after its counter is shown to share the boot CPU's epoch.", path: "tarwin/decisions/ts/ts-129-a-cpu-is-brought-into-the-clocks-only-463ea201")
enum DecisionTS129ACpuIsBroughtIntoThe463EA201 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A CPU is brought into the clocks only after its counter is shown to share the boot CPU's epoch. `CounterExchange` (`tarwin-time/Sources/TarwinTime/CounterExchange.swift`) is the mailbox both CPUs use: the asking CPU brackets the peer's read between two of its own (`CounterRendezvous`) twice, at least `minimumTicks` apart, and the verdict is `common` only when both peer reads fall inside their brackets and the second follows the first by no less than the asking CPU's counter moved less the bracket; otherwise `outsideBracket`, `notAdvancing` or `noAnswer`. The exchange is three atomic words, allocates nothing and is `@AnyContext`; rounds only increase, so an answer to an earlier round is never taken for a later one. `HostedTimekeeper.checkPeerCounter` and `answerCounterCheck` run it on the hosted machine's per-CPU counters.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 17.1 has one `Monotonic` for the system, and the time page is read on every CPU with that CPU's counter: a CPU whose counter is offset (an unsynchronized TSC, a `CNTVOFF` left by firmware) would read a different time from the same page. The logic existed only in the bare-metal probe's test source (`tests/SMPClock.swift`); in the core it is in the kernel profile, where a kernel can call it; the probe still carries its own copy.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2466, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
