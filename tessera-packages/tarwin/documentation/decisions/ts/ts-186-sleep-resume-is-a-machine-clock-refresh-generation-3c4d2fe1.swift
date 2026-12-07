import DocKit

/// DocKit conversion of `TS-186` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "TS-186 — Sleep resume is a machine clock-refresh generation with a distinct target-service half.…", path: "tarwin/decisions/ts/ts-186-sleep-resume-is-a-machine-clock-refresh-generation-3c4d2fe1")
enum DecisionTS186SleepResumeIsAMachineClock3C4D2FE1 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Sleep resume is a machine clock-refresh generation with a distinct target-service half. `deepResumeClockAndRefreshMachine` requires the initiator in the captured target set, publishes exactly one resumed clock through the Power resource, discards the initiating lane's pre-sleep comparator-program belief inside the local refresh, republishes lane-owned and external deadline projections in the new counter epoch, programs the local architectural comparator and only then accepts remote delivery. `deepServeClockResumeRefresh` samples the exact owed ticket on a target CPU, discards that lane's pre-sleep comparator-program belief before any snapshot or acknowledgment outcome, republishes lane and external projections, programs the target's comparator and only then acknowledges; interruption-safe forms mask the complete local or target critical section. Using the awake-clock service for resume is not a valid substitute because it preserves comparator bookkeeping.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        TS-182 through TS-185 made awake clock transitions machine-exact, but sleep resume replaces every CPU's architectural counter/compare epoch. A lane whose bookkeeping names the same compare value the new epoch needs would otherwise skip the hardware program after power loss even though the machine no longer holds that compare, leaving every timer on that CPU without its architectural retest. The discard is harmless after an intentional disarm and essential after power-down or reset, so it belongs structurally in the resume package boundary rather than in every caller. Completion remains the rendezvous's exact per-target acknowledgment and abandonment/retry semantics rather than a scan of unrelated CPUs. Tests: `DeepClockRefreshRendezvousTests` machine-resume same-value comparator repair, authorization and initiator refusal, projection ordering, and interrupt-mask cases.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 3133, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
