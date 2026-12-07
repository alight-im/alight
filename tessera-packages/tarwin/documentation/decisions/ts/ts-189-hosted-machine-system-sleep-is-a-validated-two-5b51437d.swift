import DocKit

/// DocKit conversion of `TS-189` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "TS-189 — Hosted machine system sleep is a validated two-phase comparator transition.", path: "tarwin/decisions/ts/ts-189-hosted-machine-system-sleep-is-a-validated-two-5b51437d")
enum DecisionTS189HostedMachineSystemSleepIsA5B51437D {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Hosted machine system sleep is a validated two-phase comparator transition. Suspend completion requires exact per-CPU disarm acknowledgments before secondary parking, memory self-refresh and the suspending CPU's deepest idle; an independent alarm is derived through `deepSleepClockPlan` from the lanes' Boot wake timers; an external wake may end the sleep before that alarm; and resume completion requires each target CPU to republish in the new epoch and reprogram its own comparator before acknowledgment. The validation uses a Boot deadline whose required compare word is numerically unchanged across the sleep, so early or missing delivery proves that either machine ordering or comparator repair regressed, while Monotonic must stand still and Boot must advance exactly by the slept interval.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        TS-188 bound the hosted architectural comparator to the deep lane, but the machine evidence covered only awake UTC correction. Sleep is the transition in which comparator state is explicitly removed and the counter epoch is re-established: without hosted evidence the rendezvous unit tests could pass while a real parked CPU never serviced disarm, a resume acknowledgment preceded the remote program, or the unchanged compare word was never rewritten into hardware. The boot CPU's suspended idle, memory self-refresh ordering and wake-alarm withdrawal are observable machine behavior rather than model hardware. Test: `HostedDeepTimerMachineTests.testMachineSuspendResumeDisarmsAndRepairsEveryComparator`.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 104, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
