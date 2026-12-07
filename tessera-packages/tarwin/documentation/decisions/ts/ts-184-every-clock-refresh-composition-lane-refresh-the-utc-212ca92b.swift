import DocKit

/// DocKit conversion of `TS-184` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "TS-184 — Every clock-refresh composition — lane refresh, the UTC step/slew/leap lane and machine…", path: "tarwin/decisions/ts/ts-184-every-clock-refresh-composition-lane-refresh-the-utc-212ca92b")
enum DecisionTS184EveryClockRefreshCompositionLaneRefresh212CA92B {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Every clock-refresh composition — lane refresh, the UTC step/slew/leap lane and machine forms, the target-CPU rendezvous service, sleep resume and all interrupt-safe forms — carries a `DeepClockRefreshRepublish` closure that republishes the lane's external deadline projections inside the same kernel-clock snapshot as the lane-owned republication, after it and before the single comparator replan. Its result is part of `publicationsCurrent`, so a failed external projection is uncertainty rather than silent completion, and the interrupt-safe forms hold the mask across the external republication exactly as across the lane-owned half. The default closure publishes nothing and is correct only for lanes carrying no external wall-clock sources.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        TS-182 and TS-183 made machine completion evidence exact for lane-owned Monotonic and Boot deadlines, but a UTC step, slew or leap smear changes the Boot projection of every wall-clock deadline without touching those queues, and the lane cannot republish sources it does not own. Without the hook a target CPU could refresh, reprogram its comparator from the pre-transition UTC projection and acknowledge — completion evidence for timer state the machine does not have, leaving wall-clock timers firing at the stale instant on every CPU. Resume carries the same hook because the counter epoch is re-established there even though a pure UTC projection is invariant across the sleep itself. Tests: `DeepClockTransitionTests` projection ordering, stale-evidence, failure and interrupt-mask cases plus the resume case; `DeepClockRefreshRendezvousTests.testTargetServiceRepublishesUTCProjectionBeforeAcknowledging`.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 139, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
