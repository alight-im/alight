import DocKit

/// DocKit conversion of `IP-074` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "IP-074 — Signal waits and timers a port's submission ring carries are armed in the native kernel…", path: "tarwin/decisions/ip/ip-074-signal-waits-and-timers-a-port-s-submission-27edf652")
enum DecisionIP074SignalWaitsAndTimersAPort27EDF652 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Signal waits and timers a port's submission ring carries are armed in the native kernel by `KernelRingSignals` and `KernelRingTimers`, the `waitSignal` and `setTimer` halves of a machine's `PortRingBackend`. The turn holds the caller's handle table and the port, and an observer list or timer shard is ordered before a port, so the turn takes them only without waiting (`KernelObserverSpace.tryWithList`, `KernelTimerSpace.tryWithShard`, a bounded number of attempts). When it cannot, the backend answers the new `busy` case of `SignalArmResult` and `TimerArmResult`: `CorePortRingWork` completes nothing, leaves the record unacknowledged in the submission ring and reports `scheduleTurn` for the port, so a later turn carries the same record out. A timer armed on a port other than the turn's is busy too: the turn never locks a second port, it hands the arming to `KernelTimerSpace.superseded`, whose `settle` withdraws it and completes it as Cancelled (`TimerTable.withdraw`), and the timer is armed on the following turn. The name is checked for existence, type, rights and the wake entitlement before an arming on another port is touched. System calls never see `busy`; their mapping treats it as the limit error only to stay total.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §10.5 rule 2 has the ring carry signal waits and timers but does not say how an arming made under the port's lock meets a delivery that takes the list or shard first and the port second. Waiting would deadlock against a delivery; reversing the order everywhere would put every signal change and timer fire behind a port. The ring already keeps a record the backend has no capacity for, so leaving it for another turn needs no storage per pending submission and no bound on how many can be pending. Completing the replaced arming from `settle` keeps `Timer.set`'s rule (the replaced arming completes as Cancelled) without one port's lock being taken under another's, which two rings re-arming each other's timers would turn into a deadlock.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2535, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
