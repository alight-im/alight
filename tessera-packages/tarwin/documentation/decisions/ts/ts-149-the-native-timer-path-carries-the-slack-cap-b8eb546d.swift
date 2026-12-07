import DocKit

/// DocKit conversion of `TS-149` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "TS-149 — The native timer path carries the slack cap of TS-148: TimerCallMachine gains…", path: "tarwin/decisions/ts/ts-149-the-native-timer-path-carries-the-slack-cap-b8eb546d")
enum DecisionTS149TheNativeTimerPathCarriesTheB8EB546D {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The native timer path carries the slack cap of TS-148: `TimerCallMachine` gains `callerSchedulingClass` (default nil, no cap), which the kernel answers from the thread the call is running on, and `KernelTimerContext` forwards it to `TimerCalls`, so a timer armed through `Timer.set` or `Timer.setPeriodic` on the native call context is capped by the calling thread's class exactly as on the hosted boundary. Timers armed through a port's submission ring keep the stated slack, as TS-148 already decided: the ring turn runs after the submitting thread left.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        TS-148 put the cap in `TimerCalls` behind a `TimerCaller` requirement; without a machine hook the one native conformer could only ever answer the default, so the cap would have been a behavior of the tests and the hosted kernel alone. The machine, not the context, owns the answer because the class belongs to the running thread, which the call context does not name; reading it at each arming keeps a reclassification effective at the next call, as `wakeEntitled` already does for the entitlement.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2486, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
