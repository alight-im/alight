import DocKit

/// DocKit conversion of `TS-142` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "TS-142 — Amends TS-112: balanceCluster moves a thread to a loaded processor only when that…", path: "tarwin/decisions/ts/ts-142-amends-ts-112-balancecluster-moves-a-thread-to-8d3bddb0")
enum DecisionTS142AmendsTs112BalanceclusterMovesA8D3BDDB0 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Amends TS-112: `balanceCluster` moves a thread to a loaded processor only when that processor is at least two lighter than the donor (an unloaded one is taken as before). `selectBalanceDestination` used to accept any lighter destination, so a donor with one thread waiting gave it to a processor running one thread, which then stood where the donor had.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        With the period now armed by the scheduler itself (TS-140), that exchange repeats every period in a cluster with one thread more than processors, and it took a just-woken higher-class thread away from the processor it was about to preempt: the aarch64 multiprocessor probe's UserInteractive thread no longer ran at once on every wake-up. A move that does not narrow the difference between the two run queues relieves nothing (section 12.8 balances load) and costs the thread its cache and a reschedule interrupt. The reference search in `SMPPeriodicBalanceTests` states the same rule.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2479, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
