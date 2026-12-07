import DocKit

/// DocKit conversion of `TS-148` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "TS-148 — The slack cap of section 17.2 rule 1 is applied where a timer is armed through…", path: "tarwin/decisions/ts/ts-148-the-slack-cap-of-section-17-2-rule-5526f2c1")
enum DecisionTS148TheSlackCapOfSection175526F2C1 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The slack cap of section 17.2 rule 1 is applied where a timer is armed through `Timer.set` and `Timer.setPeriodic` (`tarwin-ipc/Sources/TarwinIPCObservers/TimerCalls.swift`): the effective slack is the smaller of the stated slack and the cap of the calling thread's class, taken from `timerTolerance(forSchedulingClass:).limit(interval:)` with the interval a periodic timer's period and a one-shot's span from arming to deadline. `TimerCaller` gains `callerSchedulingClass` (the `SchedClass` numbering; default nil, which applies no cap), read before the table locks are taken because the cap is a pure function of a class that does not change during the call. This reads the rule's "up to 1 ms for UserInteractive, 5 ms for Default, 10% of the interval (at most 1 s) for Background" as what the class allows, never what it adds: a stated slack is permission, so the cap only tightens it, and "0 means precise" stands in every class. The classes the rule does not name are the nearest named band (Deadline strict, UserInitiated and Utility the Default band, as `TimerPolicy.swift` already had them). Timers armed through a port ring keep their stated slack uncapped: the ring turn runs after the submitting thread has left, so no thread's QoS can be attributed to the arming.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 17.2 rule 1 gives a timer "a slack the caller states or the thread's QoS implies", and 16-libtessera.md section 8 gives every arming a slack word of which zero means precise, so the class bands had no effect on any timer object (open question 19 of the specification audit). Reading the bands as a cap resolves the question without changing what any wire value means: a stated slack stays permission the kernel may use less of, no reading of the rule can add slack a caller did not permit without breaking precise timers, and the implication half of the rule is what governs the waits that take no slack argument (thread sleeps already apply it through `sleep(until:)`, TS-136). The cap, not a floor, is also the only reading under which a Background thread can state precise timing, which the rule's "the caller states" half requires.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2485, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
