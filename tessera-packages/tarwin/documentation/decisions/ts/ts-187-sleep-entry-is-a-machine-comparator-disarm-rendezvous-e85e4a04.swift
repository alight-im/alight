import DocKit

/// DocKit conversion of `TS-187` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "TS-187 — Sleep entry is a machine comparator-disarm rendezvous over an irreversible clock…", path: "tarwin/decisions/ts/ts-187-sleep-entry-is-a-machine-comparator-disarm-rendezvous-e85e4a04")
enum DecisionTS187SleepEntryIsAMachineComparatorE85E4A04 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Sleep entry is a machine comparator-disarm rendezvous over an irreversible clock publication. `deepSuspendClockAndDisarmMachine` requires the initiator in the captured target set, publishes exactly one suspended clock through the Power resource, disarms the initiating lane's comparator and only then accepts remote delivery. `deepServeClockSuspend` samples the exact owed ticket, disarms the target lane's architectural comparator and only then acknowledges; a ticket superseded after sampling is explicit uncertainty, never permission to rearm. Because a suspend publication cannot be republished as the same transition, `beginIrreversibleAfterPublication` activates the generation before the delivery loop and `retryDelivery` can arrange exactly the incomplete captured targets after a kick refusal rather than skipping the only ticket that can prove the machine safe to sleep. Interrupt-safe forms mask the complete initiating or target critical section, and delivery retry scans only captured targets.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        TS-186 made resume machine-exact, but sleep entry had only a one-lane suspend operation: a composition could publish Monotonic stopped while remote architectural comparators remained armed, or lose all recovery evidence when one IPI/kick refusal coincided with the irreversible clock publication. The suspend rendezvous makes the required ordering and uncertainty structural without recomputing timer deadlines, which correctly remain in their source clocks while the machine is asleep. Delivery cannot be treated as a retryable clock publication because `SystemClocks.suspend` consumes the awake counter epoch exactly once; retaining the active generation is the only fail-closed semantics that does not pretend comparator evidence exists. Tests: `DeepClockRefreshRendezvousTests` machine-suspend completion, refusal/retry, authorization, initiator, interrupt-ordering and supersession cases; benchmark: `testClockRefreshDeliveryRetryBenchmarkScansOnlyCapturedTargets`; embedded instantiation: `checkDeepClockRefreshRendezvousInstance`.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 124, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
