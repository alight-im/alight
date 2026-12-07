import DocKit

/// DocKit conversion of `TS-190` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "TS-190 — Hosted machine timer delivery is validated as exact section 17.2 coalescing and…", path: "tarwin/decisions/ts/ts-190-hosted-machine-timer-delivery-is-validated-as-exact-e6f0cb30")
enum DecisionTS190HostedMachineTimerDeliveryIsValidatedE6F0CB30 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Hosted machine timer delivery is validated as exact section 17.2 coalescing and tickless behavior: timers whose interactive-slack windows intersect are programmed as one comparator compare at the earliest closing window rather than at any deadline, no interrupt fires while the counter crosses the deadlines inside their slack, exactly one interrupt delivers every covered timer in a single drain batch at one wake-up instant, and after the batch the comparator stays disarmed however far the counter runs.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        TS-188 bound the hosted architectural comparator to the deep lane and TS-189 proved the sleep transition on it, but rules 1 and 3 of section 17.2 are machine-observable contracts the unit tests cannot prove: slack exists to minimize machine wake-ups, so the evidence must count real comparator interrupts rather than inspect queue state, and the absence of a periodic tick is only meaningful against a counter that keeps running. A drain that fired per timer, delivered early at a deadline, or left the comparator re-armed after the queue emptied would each be observable machine regressions with correct unit-level queue behavior. Test: `HostedDeepTimerMachineTests.testCoalescedTimersDrainInOneInterruptAndTheMachineNeverTicks`.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 112, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
